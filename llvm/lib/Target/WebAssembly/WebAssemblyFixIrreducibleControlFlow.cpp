//=- WebAssemblyFixIrreducibleControlFlow.cpp - Fix irreducible control flow -//
//
// Part of the LLVM Project, under the Apache License v2.0 with LLVM Exceptions.
// See https://llvm.org/LICENSE.txt for license information.
// SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception
//
//===----------------------------------------------------------------------===//
///
/// \file
/// This file implements a pass that removes irreducible control flow.
/// Irreducible control flow means multiple-entry loops, which this pass
/// transforms to have a single entry.
///
/// Note that LLVM has a generic pass that lowers irreducible control flow, but
/// it linearizes control flow, turning diamonds into two triangles, which is
/// both unnecessary and undesirable for WebAssembly.
///
/// The big picture: We recursively process each "region", defined as a group
/// of blocks with a single entry and no branches back to that entry. A region
/// may be the entire function body, or the inner part of a loop, i.e., the
/// loop's body without branches back to the loop entry. In each region we
/// identify all the strongly-connected components (SCCs). We fix up multi-entry
/// loops (SCCs) by adding a new block that can dispatch to each of the loop
/// entries, based on the value of a label "helper" variable, and we replace
/// direct branches to the entries with assignments to the label variable and a
/// branch to the dispatch block. Then the dispatch block is the single entry in
/// the loop containing the previous multiple entries. Each time we fix some
/// irreducibility, we recalculate the SCCs. After ensuring all the SCCs in a
/// region are reducible, we recurse into them. The total time complexity of
/// this pass is roughly:
/// O((NumBlocks + NumEdges) * (NumNestedLoops + NumIrreducibleLoops))
///
/// This pass is similar to what the Relooper [1] does. Both identify looping
/// code that requires multiple entries, and resolve it in a similar way (in
/// Relooper terminology, we implement a Multiple shape in a Loop shape). Note
/// also that like the Relooper, we implement a "minimal" intervention: we only
/// use the "label" helper for the blocks we absolutely must and no others. We
/// also prioritize code size and do not duplicate code in order to resolve
/// irreducibility. The graph algorithms for finding loops and entries and so
/// forth are also similar to the Relooper. The main differences between this
/// pass and the Relooper are:
///
///  * We just care about irreducibility, so we just look at loops.
///  * The Relooper emits structured control flow (with ifs etc.), while we
///    emit a CFG.
///
/// [1] Alon Zakai. 2011. Emscripten: an LLVM-to-JavaScript compiler. In
/// Proceedings of the ACM international conference companion on Object oriented
/// programming systems languages and applications companion (SPLASH '11). ACM,
/// New York, NY, USA, 301-312. DOI=10.1145/2048147.2048224
/// http://doi.acm.org/10.1145/2048147.2048224
///
//===----------------------------------------------------------------------===//

#include "MCTargetDesc/WebAssemblyMCTargetDesc.h"
#include "WebAssembly.h"
#include "WebAssemblySubtarget.h"
#include "llvm/ADT/DenseMap.h"
#include "llvm/ADT/SCCIterator.h"
#include "llvm/ADT/STLExtras.h"
#include "llvm/ADT/SmallPtrSet.h"
#include "llvm/CodeGen/MachineBasicBlock.h"
#include "llvm/CodeGen/MachineFunctionPass.h"
#include "llvm/CodeGen/MachineInstrBuilder.h"
#include "llvm/Support/CommandLine.h"
#include "llvm/Support/Debug.h"
#include "llvm/Support/ErrorHandling.h"
#include <limits>
using namespace llvm;

#define DEBUG_TYPE "wasm-fix-irreducible-control-flow"

// An EH pad cannot be a loop entry that is reached through a dispatch block,
// and CFGStackify cannot place an EH pad that heads a loop entered by unwind
// edges from inside it. On by default, the pass clones such an EH pad, with
// its EH scope, once for all of its in-loop predecessors: when it is an entry
// of an irreducible loop, and when it is the only entry of a loop. An inner EH
// pad that is shared with a block outside the loop is cloned first
// (cloneEHPadForLoop). An EH pad whose EH scope cannot be cloned on its own
// (collectEHPadScope) is an error. Off gives the behavior of earlier versions
// (the dispatch block for an irreducible loop, and no change to a loop headed
// by an EH pad).
static cl::opt<bool> WasmEHPadClone(
    "wasm-ehpad-clone", cl::Hidden,
    cl::desc("WebAssembly: Clone an EH pad, with its EH scope, for the "
             "unwind edges into it from inside a loop it enters (default: on)"),
    cl::init(true));

namespace {

using BlockVector = SmallVector<MachineBasicBlock *, 4>;
using BlockSet = SmallPtrSet<MachineBasicBlock *, 4>;

static BlockVector getSortedEntries(const BlockSet &Entries) {
  BlockVector SortedEntries(Entries.begin(), Entries.end());
  llvm::sort(SortedEntries,
             [](const MachineBasicBlock *A, const MachineBasicBlock *B) {
               auto ANum = A->getNumber();
               auto BNum = B->getNumber();
               return ANum < BNum;
             });
  return SortedEntries;
}

struct ReachabilityNode {
  MachineBasicBlock *MBB;
  SmallVector<ReachabilityNode *, 4> Succs;
  unsigned SCCId = std::numeric_limits<unsigned>::max();
};

// Analyzes the SCC (strongly-connected component) structure in a region.
// Ignores branches to blocks outside of the region, and ignores branches to the
// region entry (for the case where the region is the inner part of a loop).
class ReachabilityGraph {
public:
  ReachabilityGraph(MachineBasicBlock *Entry, const BlockSet &Blocks)
      : Entry(Entry), Blocks(Blocks) {
#ifndef NDEBUG
    // The region must have a single entry.
    for (auto *MBB : Blocks) {
      if (MBB != Entry) {
        for (auto *Pred : MBB->predecessors()) {
          assert(inRegion(Pred));
        }
      }
    }
#endif
    calculate();
  }

  // Get all blocks that are loop entries.
  const BlockSet &getLoopEntries() const { return LoopEntries; }
  const BlockSet &getLoopEntriesForSCC(unsigned SCCId) const {
    return LoopEntriesBySCC[SCCId];
  }

  unsigned getSCCId(MachineBasicBlock *MBB) const {
    return getNode(MBB)->SCCId;
  }

  friend struct GraphTraits<ReachabilityGraph *>;

private:
  MachineBasicBlock *Entry;
  const BlockSet &Blocks;

  BlockSet LoopEntries;
  SmallVector<BlockSet, 0> LoopEntriesBySCC;

  bool inRegion(MachineBasicBlock *MBB) const { return Blocks.count(MBB); }

  SmallVector<ReachabilityNode, 0> Nodes;
  DenseMap<MachineBasicBlock *, ReachabilityNode *> MBBToNodeMap;

  ReachabilityNode *getNode(MachineBasicBlock *MBB) const {
    return MBBToNodeMap.at(MBB);
  }

  void calculate();
};
} // end anonymous namespace

namespace llvm {
template <> struct GraphTraits<ReachabilityGraph *> {
  using NodeRef = ReachabilityNode *;
  using ChildIteratorType = SmallVectorImpl<NodeRef>::iterator;

  static NodeRef getEntryNode(ReachabilityGraph *G) {
    return G->getNode(G->Entry);
  }

  static inline ChildIteratorType child_begin(NodeRef N) {
    return N->Succs.begin();
  }

  static inline ChildIteratorType child_end(NodeRef N) {
    return N->Succs.end();
  }
};
} // end namespace llvm

namespace {

void ReachabilityGraph::calculate() {
  auto NumBlocks = Blocks.size();
  Nodes.assign(NumBlocks, {});

  MBBToNodeMap.clear();
  MBBToNodeMap.reserve(NumBlocks);

  // Initialize mappings.
  unsigned MBBIdx = 0;
  for (auto *MBB : Blocks) {
    auto &Node = Nodes[MBBIdx++];

    Node.MBB = MBB;
    MBBToNodeMap[MBB] = &Node;
  }

  // Add all relevant direct branches.
  MBBIdx = 0;
  for (auto *MBB : Blocks) {
    auto &Node = Nodes[MBBIdx++];

    for (auto *Succ : MBB->successors()) {
      if (Succ != Entry && inRegion(Succ)) {
        Node.Succs.push_back(getNode(Succ));
      }
    }
  }

  unsigned CurrSCCIdx = 0;
  for (auto &SCC : make_range(scc_begin(this), scc_end(this))) {
    LoopEntriesBySCC.push_back({});
    auto &SCCLoopEntries = LoopEntriesBySCC.back();

    for (auto *Node : SCC) {
      // Make sure nodes are only ever assigned one SCC
      assert(Node->SCCId == std::numeric_limits<unsigned>::max());

      Node->SCCId = CurrSCCIdx;
    }

    bool SelfLoop = false;
    if (SCC.size() == 1) {
      auto &Node = SCC[0];

      for (auto *Succ : Node->Succs) {
        if (Succ == Node) {
          SelfLoop = true;
          break;
        }
      }
    }

    // Blocks outside any (multi-block) loop will be isolated in their own
    // single-element SCC. Thus blocks that are in a loop are those in
    // multi-element SCCs or are self-looping.
    if (SCC.size() > 1 || SelfLoop) {
      // Find the loop entries - loop body blocks with predecessors outside
      // their SCC
      for (auto *Node : SCC) {
        if (Node->MBB == Entry)
          continue;

        for (auto *Pred : Node->MBB->predecessors()) {
          // This test is accurate despite not having assigned all nodes an SCC
          // yet. We only care if a node has been assigned into this SCC or not.
          if (getSCCId(Pred) != CurrSCCIdx) {
            LoopEntries.insert(Node->MBB);
            SCCLoopEntries.insert(Node->MBB);
          }
        }
      }
    }
    ++CurrSCCIdx;
  }

#ifndef NDEBUG
  // Make sure all nodes have been processed
  for (auto &Node : Nodes) {
    assert(Node.SCCId != std::numeric_limits<unsigned>::max());
  }
#endif
}

class WebAssemblyFixIrreducibleControlFlow final : public MachineFunctionPass {
  StringRef getPassName() const override {
    return "WebAssembly Fix Irreducible Control Flow";
  }

  bool runOnMachineFunction(MachineFunction &MF) override;

  bool processRegion(MachineBasicBlock *Entry, BlockSet &Blocks,
                     MachineFunction &MF);

  void makeSingleEntryLoop(const BlockSet &Entries, BlockSet &Blocks,
                           MachineFunction &MF, const ReachabilityGraph &Graph);

  // The EH pads this run made as clones. A clone is not cloned again as a loop
  // entry, which bounds the cloning: each such clone takes an original EH pad
  // off a loop entry. (As an inner EH pad, a clone may be split once more; see
  // cloneEHPadForLoop.)
  BlockSet ClonedEHPads;

public:
  static char ID; // Pass identification, replacement for typeid
  WebAssemblyFixIrreducibleControlFlow() : MachineFunctionPass(ID) {}
};

static bool hasEHPadEntry(const BlockSet &Entries) {
  return llvm::any_of(Entries,
                      [](MachineBasicBlock *MBB) { return MBB->isEHPad(); });
}

static MachineInstr *cloneInstrIntoBlock(MachineInstr &MI,
                                         MachineBasicBlock *Clone,
                                         MachineFunction &MF,
                                         const TargetInstrInfo &TII) {
  // EH_LABEL contains an MCSymbol for exception ranges. Do not reuse the same
  // symbol in both the original and the cloned block.
  if (MI.getOpcode() == WebAssembly::EH_LABEL) {
    MCSymbol *Sym = MF.getContext().createTempSymbol();
    return BuildMI(*Clone, Clone->end(), MI.getDebugLoc(),
                   TII.get(WebAssembly::EH_LABEL))
        .addSym(Sym)
        .getInstr();
  }

  MachineInstr *NewMI = MF.CloneMachineInstr(&MI);
  Clone->push_back(NewMI);
  return NewMI;
}

static MachineBasicBlock *
getImplicitFallthroughSuccessor(MachineBasicBlock *MBB) {
  MachineBasicBlock *Fallthrough = MBB->getFallThrough(false);
  if (!Fallthrough || Fallthrough->isEHPad())
    return nullptr;
  return Fallthrough;
}

static void makeFallthroughExplicitIfNeeded(MachineBasicBlock *MBB,
                                            const TargetInstrInfo &TII) {
  MachineBasicBlock *Fallthrough = getImplicitFallthroughSuccessor(MBB);
  if (!Fallthrough)
    return;

  // MBB currently reaches Fallthrough by layout fallthrough. Preserve that
  // edge before inserting another block after MBB.
  TII.insertUnconditionalBranch(*MBB, Fallthrough, DebugLoc());
}

// Whether MBB leaves its EH scope, with a catchret or a cleanupret.
static bool leavesEHScope(const MachineBasicBlock *MBB) {
  return llvm::any_of(MBB->terminators(), [](const MachineInstr &MI) {
    return MI.isEHScopeReturn();
  });
}

/// Collects the EH scope of EHPad into Scope, EHPad first: EHPad and the
/// blocks it reaches through normal edges, up to the blocks that leave the
/// scope with a catchret or a cleanupret. Unwind edges are not followed, so
/// the EH pads they reach (a child scope, or this scope's own unwind
/// destination) are not part of it.
///
/// A clone of EHPad has to take its scope along. A CLEANUPRET names the EH
/// pad whose exception it rethrows, and LateEHPrepare gives each RETHROW from
/// llvm.wasm.rethrow (a typed catch that does not match) the EH pad it finds
/// through the RETHROW's predecessors. A scope block shared by EHPad and its
/// clone would rethrow EHPad's exception from the clone (a stale or unset
/// exnref), or leave LateEHPrepare two EH pads to choose from.
///
/// Returns false when the scope cannot be cloned on its own: a child scope's
/// catchret returns into it, a block other than EHPad is also entered from
/// outside the scope, or the scope reaches the function entry or one of Avoid
/// (the in-loop predecessors that get the clone) or EHPad is one of Avoid. A
/// catchret's second operand is the EH pad of the scope it returns to, so a
/// child catchret is found even when its destination is reached from EHPad
/// through the child alone, which the walk over normal edges does not see.
static bool collectEHPadScope(MachineBasicBlock *EHPad,
                              ArrayRef<MachineBasicBlock *> Avoid,
                              SmallVectorImpl<MachineBasicBlock *> &Scope) {
  MachineFunction &MF = *EHPad->getParent();
  SmallPtrSet<MachineBasicBlock *, 8> InScope;
  Scope.clear();
  if (llvm::is_contained(Avoid, EHPad))
    return false;
  Scope.push_back(EHPad);
  InScope.insert(EHPad);
  for (unsigned I = 0; I != Scope.size(); ++I) {
    MachineBasicBlock *MBB = Scope[I];
    if (leavesEHScope(MBB))
      continue;
    for (MachineBasicBlock *Succ : MBB->successors()) {
      if (Succ->isEHPad())
        continue;
      if (Succ == &MF.front() || llvm::is_contained(Avoid, Succ))
        return false;
      if (InScope.insert(Succ).second)
        Scope.push_back(Succ);
    }
  }
  for (MachineBasicBlock *MBB : llvm::drop_begin(Scope))
    for (MachineBasicBlock *Pred : MBB->predecessors())
      if (!InScope.count(Pred))
        return false;
  for (MachineBasicBlock &MBB : MF)
    for (const MachineInstr &MI : MBB.terminators())
      if (MI.getOpcode() == WebAssembly::CATCHRET &&
          MI.getOperand(1).getMBB() == EHPad)
        return false;
  return true;
}

/// Clones Scope (from collectEHPadScope; Scope's first block is the EH pad)
/// once for Preds, the in-loop predecessors of the EH pad, and makes each of
/// them unwind to the cloned EH pad.
///
/// Preds share one clone. CFGSort and CFGStackify read an EH pad's next unwind
/// destination from its first predecessor. If two blocks of the loop unwind to
/// the same inner EH pad and then to this one, a clone for each of them would
/// leave the inner EH pad with two next unwind destinations. cloneEHPadForLoop
/// deals with an inner EH pad that a block outside the loop unwinds to as well.
///
/// A predecessor may be an EH pad itself: a cleanup whose cleanupret, in the
/// EH pad's own block, unwinds to this one, or a clone of such a cleanup. Its
/// CLEANUPRET names its own EH pad, not its unwind destination, so moving the
/// unwind edge is enough there too.
///
/// Before:
///
///   external EH
///       |
///       v
///   original.catch [EHPad] ---> body <--- external normal
///       ^                      |
///       |                      | unwind
///       +----------------------+
///
/// After:
///
///   external EH
///       |
///       v
///   original.catch [EHPad] ---> body <--- external normal
///                              |
///                              | unwind
///                              v
///                       cloned.catch [EHPad]
///                              |
///                              +---> original EH continuation
///
/// The clones go right after the first of Preds, in Scope's order. Each copies
/// its block's EH flags, live-ins, instructions (cloned EH_LABELs get fresh
/// symbols) and successors. A branch between two blocks of the scope, and the
/// EH pad operand of a CLEANUPRET or RETHROW in it, name the clones; an edge
/// that leaves the scope (a catchret's destination, an unwind edge) keeps its
/// target. Implicit fallthroughs, that predecessor's and the scope's, become
/// explicit branches. A clone is added to Blocks when its original is in it,
/// and the cloned EH pad to ClonedEHPads.
///
/// Exceptional successors stay direct-to-EHPad (a machine verifier
/// invariant). The original EH pad is out of the loop. What it goes on to in
/// the loop is an entry of the loop now: a normal block, as above, or the next
/// EH pad (the catchpad a cleanup unwinds to), which then gets its own clone.
static void cloneEHPadScope(ArrayRef<MachineBasicBlock *> Scope,
                            ArrayRef<MachineBasicBlock *> Preds,
                            BlockSet &Blocks, BlockSet &ClonedEHPads,
                            MachineFunction &MF) {
  const TargetInstrInfo &TII = *MF.getSubtarget().getInstrInfo();
  MachineBasicBlock *EHPad = Scope.front();

  LLVM_DEBUG({
    dbgs() << "Cloning the EH scope of ";
    EHPad->printName(dbgs());
    dbgs() << " (" << Scope.size() << " blocks) for";
    for (MachineBasicBlock *Pred : Preds) {
      dbgs() << ' ';
      Pred->printName(dbgs());
    }
    dbgs() << "\n";
  });

  // Remember the fallthroughs before the layout changes: inserting the clones
  // right after LayoutPred would otherwise break LayoutPred's. The other
  // predecessors stay where they are.
  MachineBasicBlock *LayoutPred = Preds.front();
  SmallVector<MachineBasicBlock *, 8> Fallthroughs;
  for (MachineBasicBlock *MBB : Scope)
    Fallthroughs.push_back(getImplicitFallthroughSuccessor(MBB));
  makeFallthroughExplicitIfNeeded(LayoutPred, TII);

  DenseMap<MachineBasicBlock *, MachineBasicBlock *> CloneOf;
  MachineFunction::iterator InsertPt = std::next(LayoutPred->getIterator());
  for (MachineBasicBlock *MBB : Scope) {
    MachineBasicBlock *Clone = MF.CreateMachineBasicBlock(MBB->getBasicBlock());
    MF.insert(InsertPt, Clone);
    CloneOf[MBB] = Clone;
  }

  for (auto [MBB, Fallthrough] : llvm::zip_equal(Scope, Fallthroughs)) {
    MachineBasicBlock *Clone = CloneOf[MBB];
    Clone->setIsEHPad(MBB->isEHPad());
    Clone->setIsEHScopeEntry(MBB->isEHScopeEntry());
    Clone->setIsEHFuncletEntry(MBB->isEHFuncletEntry());
    Clone->setIsCleanupFuncletEntry(MBB->isCleanupFuncletEntry());

    // Keep virtual registers unchanged because the code after the scope is
    // shared and may use values defined in either copy.
    for (const MachineBasicBlock::RegisterMaskPair &LI : MBB->liveins())
      Clone->addLiveIn(LI);

    for (MachineInstr &MI : *MBB) {
      MachineInstr *NewMI = cloneInstrIntoBlock(MI, Clone, MF, TII);
      for (MachineOperand &MO : NewMI->operands())
        if (MO.isMBB())
          if (MachineBasicBlock *C = CloneOf.lookup(MO.getMBB()))
            MO.setMBB(C);
    }

    for (auto SI = MBB->succ_begin(), SE = MBB->succ_end(); SI != SE; ++SI)
      Clone->copySuccessor(MBB, SI);
    for (MachineBasicBlock *Succ : MBB->successors())
      if (MachineBasicBlock *C = CloneOf.lookup(Succ))
        Clone->replaceSuccessor(Succ, C);

    // A clone is not laid out before its original's fallthrough successor.
    if (Fallthrough) {
      MachineBasicBlock *C = CloneOf.lookup(Fallthrough);
      TII.insertUnconditionalBranch(*Clone, C ? C : Fallthrough, DebugLoc());
    }

    if (Blocks.count(MBB))
      Blocks.insert(Clone);
  }

  // The exceptional successor of each predecessor is now the cloned EH pad, not
  // a routing block.
  for (MachineBasicBlock *Pred : Preds)
    Pred->ReplaceUsesOfBlockWith(EHPad, CloneOf[EHPad]);
  ClonedEHPads.insert(CloneOf[EHPad]);
}

/// Whether the EH scope of From unwinds into the EH pad To: whether To is
/// reached from From through unwind edges and blocks of the EH scopes on the
/// way, without a catchret. This does not follow an exception that From's catch
/// does not take, which goes on to the EH pad listed after From in From's
/// predecessors: that is no edge of From, and cloning To first does not move it
/// onto To's clone (cloneEHPadForLoop separates the two lists).
static bool unwindsInto(const MachineBasicBlock *From,
                        const MachineBasicBlock *To) {
  SmallPtrSet<const MachineBasicBlock *, 8> Visited;
  SmallVector<const MachineBasicBlock *, 8> Worklist;
  Visited.insert(From);
  Worklist.push_back(From);
  while (!Worklist.empty()) {
    const MachineBasicBlock *MBB = Worklist.pop_back_val();
    if (llvm::any_of(MBB->terminators(), [](const MachineInstr &MI) {
          return MI.getOpcode() == WebAssembly::CATCHRET;
        }))
      continue;
    for (const MachineBasicBlock *Succ : MBB->successors()) {
      if (Succ == To)
        return true;
      if (Visited.insert(Succ).second)
        Worklist.push_back(Succ);
    }
  }
  return false;
}

/// Whether an exception that reaches EHPad can go past it, to the EH pad listed
/// after it in its predecessors' successors: whether its catch names a tag. An
/// EH pad without a catch instruction (a cleanup, or a catch that does not read
/// the exception) gets a catch_all in LateEHPrepare. That pass also hoists a
/// catch from a later block of the EH scope, so look at the whole scope here.
/// A child scope's catchret is not followed, as in that pass, which finds no EH
/// pad for a catch reached only that way. There is none: WasmEHPrepare puts the
/// catch in the EH pad's own block.
static bool canPassExceptionOn(const MachineBasicBlock *EHPad) {
  SmallPtrSet<const MachineBasicBlock *, 8> Visited;
  SmallVector<const MachineBasicBlock *, 8> Worklist;
  Visited.insert(EHPad);
  Worklist.push_back(EHPad);
  while (!Worklist.empty()) {
    const MachineBasicBlock *MBB = Worklist.pop_back_val();
    for (const MachineInstr &MI : *MBB)
      if (WebAssembly::isCatch(MI.getOpcode()))
        return !WebAssembly::isCatchAll(MI.getOpcode());
    if (leavesEHScope(MBB))
      continue;
    for (const MachineBasicBlock *Succ : MBB->successors())
      if (!Succ->isEHPad() && Visited.insert(Succ).second)
        Worklist.push_back(Succ);
  }
  return false;
}

/// Collects into InnerEHPads the EH pads whose next unwind destination, as read
/// from Pred's successors, changes when Pred gets a clone of EHPad or of an EH
/// pad collected here: the ones that Pred, a predecessor of EHPad, lists before
/// EHPad and after the last catch_all before EHPad. A catch_all has no use for
/// its next unwind destination, and it keeps its place in the list, so the EH
/// pads up to it are not collected.
///
/// Returns whether an exception from Pred can reach EHPad. It goes to the first
/// EH pad in the list, and on to the next one when the catch does not take it,
/// so none gets past a catch_all. The EH pads behind a catch_all are collected
/// all the same: exceptions can reach them from their other predecessors, and
/// CFGStackify may read their next unwind destination from Pred.
static bool
collectInnerEHPads(const MachineBasicBlock *Pred,
                   const MachineBasicBlock *EHPad,
                   SmallVectorImpl<MachineBasicBlock *> &InnerEHPads) {
  bool ReachesEHPad = true;
  InnerEHPads.clear();
  for (MachineBasicBlock *Succ : Pred->successors()) {
    if (Succ == EHPad)
      return ReachesEHPad;
    if (!Succ->isEHPad())
      continue;
    if (canPassExceptionOn(Succ)) {
      InnerEHPads.push_back(Succ);
    } else {
      InnerEHPads.clear();
      ReachesEHPad = false;
    }
  }
  llvm_unreachable("EHPad is not a successor of Pred");
}

/// Whether an exception from Pred, a predecessor of EHPad, can reach EHPad.
static bool exceptionReaches(const MachineBasicBlock *Pred,
                             const MachineBasicBlock *EHPad) {
  SmallVector<MachineBasicBlock *, 4> InnerEHPads;
  return collectInnerEHPads(Pred, EHPad, InnerEHPads);
}

/// The error for a loop that cloneEHPadForLoop could not take EHPad out of.
[[noreturn]] static void reportEHPadLoop(const MachineBasicBlock *EHPad,
                                         const BlockSet &ClonedEHPads) {
  StringRef Reason =
      ClonedEHPads.contains(EHPad)
          ? "a loop entered at a cloned EH pad is not supported"
          : "a loop entered at an EH pad whose EH scope cannot be cloned on "
            "its own is not supported";
  reportFatalUsageError("in function " + EHPad->getParent()->getName() + ": " +
                        Reason);
}

/// Makes one clone towards taking EHPad, an entry of a loop, out of that loop.
/// InLoopPreds are EHPad's predecessors in the loop. The caller recomputes the
/// SCCs after each clone and comes back while EHPad is still a loop entry.
/// Returns false, with nothing changed, when EHPad cannot be cloned. Reports an
/// error when an inner EH pad has to be cloned first and cannot be.
///
/// The clone is EHPad's, unless an inner EH pad X that InLoopPreds list before
/// EHPad is also unwound to from outside InLoopPreds:
///
///   outside:  unwinds to X, then EHPad
///   inside:   unwinds to X, then EHPad
///
/// With EHPad cloned for the inside block, X would have two next unwind
/// destinations, EHPad and its clone. CFGStackify reads one of them, and may
/// find no try that is in scope for it. It then takes the destination for one
/// that was removed, and an exception that X does not catch skips EHPad and
/// goes to the caller, with no error. So X is cloned first, for the inside
/// blocks that unwind to it. After that, each copy of X has one next unwind
/// destination.
///
/// This holds too when the inside block lists a catch_all before X. Its own
/// exceptions never get to X then, but the outside block's do, and X would have
/// the same two next unwind destinations.
///
/// When no exception from any predecessor of X, in the loop or not, reaches X,
/// the next unwind destination of X does not matter, and X stays as it is.
/// Cloning it could break a loop that is left alone and compiles correctly. The
/// next inner EH pad can still need a clone: a block that does not list X may
/// unwind to it.
///
/// When an exception does reach X and X's EH scope cannot be cloned, it is an
/// error, also when no exception from inside the loop reaches EHPad. If X is in
/// the loop, it is an entry that cannot be cloned itself. If not, CFGSort puts
/// the original EHPad before the loop, and X, which the loop unwinds to, after
/// it. So EHPad and its clone both come before X, and no try around X can lead
/// to either. X can be outside the loop because a child catchswitch may unwind
/// to the caller when X itself unwinds to EHPad.
///
/// X may be a clone. This still ends. Each such step parts the predecessors of
/// X in the loop from the ones outside it. The new predecessors it gives other
/// EH pads are blocks of X's cloned scope, which unwind to children of X and to
/// EH pads that come after X, never to X or to an EH pad that unwinds into X.
static bool cloneEHPadForLoop(MachineBasicBlock *EHPad,
                              ArrayRef<MachineBasicBlock *> InLoopPreds,
                              BlockSet &Blocks, BlockSet &ClonedEHPads,
                              MachineFunction &MF) {
  if (ClonedEHPads.count(EHPad))
    return false;

  auto IsOutside = [&](const MachineBasicBlock *MBB) {
    return !llvm::is_contained(InLoopPreds, MBB);
  };
  SmallVector<MachineBasicBlock *, 8> Scope;
  SmallVector<MachineBasicBlock *, 4> InnerEHPads;
  for (const MachineBasicBlock *Pred : InLoopPreds) {
    collectInnerEHPads(Pred, EHPad, InnerEHPads);
    for (MachineBasicBlock *Inner : InnerEHPads) {
      auto Reaches = [&](const MachineBasicBlock *MBB) {
        return exceptionReaches(MBB, Inner);
      };
      if (llvm::none_of(Inner->predecessors(), IsOutside) ||
          llvm::none_of(Inner->predecessors(), Reaches))
        continue;
      SmallVector<MachineBasicBlock *, 4> InnerPreds(InLoopPreds);
      llvm::erase_if(InnerPreds, [&](const MachineBasicBlock *MBB) {
        return !MBB->isSuccessor(Inner);
      });
      if (!collectEHPadScope(Inner, InnerPreds, Scope))
        reportEHPadLoop(EHPad, ClonedEHPads);
      cloneEHPadScope(Scope, InnerPreds, Blocks, ClonedEHPads, MF);
      return true;
    }
  }

  if (!collectEHPadScope(EHPad, InLoopPreds, Scope))
    return false;
  cloneEHPadScope(Scope, InLoopPreds, Blocks, ClonedEHPads, MF);
  return true;
}

/// The predecessors of EHPad, a loop entry, that are in its loop.
static SmallVector<MachineBasicBlock *, 4>
getInLoopPredecessors(MachineBasicBlock *EHPad, const BlockSet &Blocks,
                      const ReachabilityGraph &Graph) {
  const unsigned SCCId = Graph.getSCCId(EHPad);
  SmallVector<MachineBasicBlock *, 4> InLoopPreds;
  for (MachineBasicBlock *Pred : EHPad->predecessors())
    if (Blocks.count(Pred) && Graph.getSCCId(Pred) == SCCId &&
        !llvm::is_contained(InLoopPreds, Pred))
      InLoopPreds.push_back(Pred);
  assert(!InLoopPreds.empty() &&
         "EH pad loop entry must have an in-loop predecessor");
  return InLoopPreds;
}

/// Fixes an irreducible SCC whose entries include an EH pad without routing
/// exceptional edges through normal dispatch blocks: one EH pad entry gets its
/// EH scope cloned once, for all of its same-SCC predecessors (or one inner EH
/// pad does, see cloneEHPadForLoop). External EH predecessors keep the original
/// EH pad. The caller recomputes the SCCs and comes back for any other EH pad
/// entry, so every predecessor seen here is in Graph.
///
/// The EH pad entry taken is the first, in block order, that no other EH pad
/// entry unwinds into. Say the EH pad entry X unwinds into the EH pad entry Y.
/// With Y cloned first, X unwinds to Y's clone. Cloning X then takes the
/// original X out of the loop, and its unwind edge enters the loop at Y's
/// clone. With X cloned first, both copies of X unwind to Y, and Y's clone
/// takes only the edge from X's clone.
static void cloneEHPadEntriesForBackedges(const BlockSet &Entries,
                                          BlockSet &Blocks,
                                          BlockSet &ClonedEHPads,
                                          MachineFunction &MF,
                                          const ReachabilityGraph &Graph) {
  assert(hasEHPadEntry(Entries) && "Expected an EH pad entry");

  BlockVector EHPads;
  for (MachineBasicBlock *Entry : getSortedEntries(Entries))
    if (Entry->isEHPad())
      EHPads.push_back(Entry);
  auto It = llvm::find_if(EHPads, [&](MachineBasicBlock *EHPad) {
    return llvm::none_of(EHPads, [&](MachineBasicBlock *Other) {
      return Other != EHPad && unwindsInto(Other, EHPad);
    });
  });
  MachineBasicBlock *EHPadEntry = It == EHPads.end() ? EHPads.front() : *It;

  if (!cloneEHPadForLoop(EHPadEntry,
                         getInLoopPredecessors(EHPadEntry, Blocks, Graph),
                         Blocks, ClonedEHPads, MF))
    reportEHPadLoop(EHPadEntry, ClonedEHPads);
}

bool WebAssemblyFixIrreducibleControlFlow::processRegion(
    MachineBasicBlock *Entry, BlockSet &Blocks, MachineFunction &MF) {
  bool Changed = false;
  // Remove irreducibility before processing child loops, which may take
  // multiple iterations.
  while (true) {
    ReachabilityGraph Graph(Entry, Blocks);

    bool FoundIrreducibility = false;

    for (auto *LoopEntry : getSortedEntries(Graph.getLoopEntries())) {
      // Find mutual entries - all entries which can reach this one, and
      // are reached by it (that always includes LoopEntry itself). All mutual
      // entries must be in the same SCC, so if we have more than one, then we
      // have irreducible control flow.
      //
      // (Note that we need to sort the entries here, as otherwise the order can
      // matter: being mutual is a symmetric relationship, and each set of
      // mutuals will be handled properly no matter which we see first. However,
      // there can be multiple disjoint sets of mutuals, and which we process
      // first changes the output.)
      //
      // Note that irreducibility may involve inner loops, e.g. imagine A
      // starts one loop, and it has B inside it which starts an inner loop.
      // If we add a branch from all the way on the outside to B, then in a
      // sense B is no longer an "inner" loop, semantically speaking. We will
      // fix that irreducibility by adding a block that dispatches to either
      // either A or B, so B will no longer be an inner loop in our output.
      // (A fancier approach might try to keep it as such.)
      //
      // Note that we still need to recurse into inner loops later, to handle
      // the case where the irreducibility is entirely nested - we would not
      // be able to identify that at this point, since the enclosing loop is
      // a group of blocks all of whom can reach each other. (We'll see the
      // irreducibility after removing branches to the top of that enclosing
      // loop.)
      auto &MutualLoopEntries =
          Graph.getLoopEntriesForSCC(Graph.getSCCId(LoopEntry));

      if (MutualLoopEntries.size() > 1) {
        if (WasmEHPadClone && hasEHPadEntry(MutualLoopEntries)) {
          // EH pad entries cannot be routed through the normal dispatch block
          // strategy, so split the in-loop EH backedges instead.
          cloneEHPadEntriesForBackedges(MutualLoopEntries, Blocks,
                                        ClonedEHPads, MF, Graph);
        } else {
          makeSingleEntryLoop(MutualLoopEntries, Blocks, MF, Graph);
        }
        FoundIrreducibility = true;
        Changed = true;
        break;
      }

      // A reducible loop whose only entry is an EH pad: the unwind edges into
      // it from inside the loop are backedges to the header, and CFGStackify
      // cannot express them (the pad's try_table ends before the pad, so a
      // throw after the pad cannot reach it). Give those edges a clone of the
      // pad and its EH scope, so the pad is no longer in the loop.
      //
      // When that is not possible, it is an error, as for an irreducible loop:
      // without assertions CFGStackify can emit a module that is not valid or
      // that loses the exception. The loop is left as it is only when no
      // exception reaches the pad from inside the loop, because an EH pad
      // listed before it takes them all. Such a loop can compile correctly.
      // (cloneEHPadForLoop reports the error for an inner EH pad itself.)
      if (WasmEHPadClone && LoopEntry->isEHPad()) {
        SmallVector<MachineBasicBlock *, 4> InLoopPreds =
            getInLoopPredecessors(LoopEntry, Blocks, Graph);
        if (cloneEHPadForLoop(LoopEntry, InLoopPreds, Blocks, ClonedEHPads,
                              MF)) {
          FoundIrreducibility = true;
          Changed = true;
          break;
        }
        if (llvm::any_of(InLoopPreds, [&](const MachineBasicBlock *Pred) {
              return exceptionReaches(Pred, LoopEntry);
            }))
          reportEHPadLoop(LoopEntry, ClonedEHPads);
      }
    }

    // Only go on to actually process the inner loops when we are done
    // removing irreducible control flow and changing the graph. Modifying
    // the graph as we go is possible, and that might let us avoid looking at
    // the already-fixed loops again if we are careful, but all that is
    // complex and bug-prone. Since irreducible loops are rare, just starting
    // another iteration is best.
    if (FoundIrreducibility) {
      continue;
    }

    for (auto *LoopEntry : Graph.getLoopEntries()) {
      BlockSet InnerBlocks;

      auto EntrySCCId = Graph.getSCCId(LoopEntry);
      for (auto *Block : Blocks) {
        if (EntrySCCId == Graph.getSCCId(Block)) {
          InnerBlocks.insert(Block);
        }
      }

      // Each of these calls to processRegion may change the graph, but are
      // guaranteed not to interfere with each other. The only changes we make
      // to the graph are to add blocks on the way to a loop entry. As the
      // loops are disjoint, that means we may only alter branches that exit
      // another loop, which are ignored when recursing into that other loop
      // anyhow.
      if (processRegion(LoopEntry, InnerBlocks, MF)) {
        Changed = true;
      }
    }

    return Changed;
  }
}

// Given a set of entries to a single loop, create a single entry for that
// loop by creating a dispatch block for them, routing control flow using
// a helper variable. Also updates Blocks with any new blocks created, so
// that we properly track all the blocks in the region. But this does not update
// ReachabilityGraph; this will be updated in the caller of this function as
// needed.
void WebAssemblyFixIrreducibleControlFlow::makeSingleEntryLoop(
    const BlockSet &Entries, BlockSet &Blocks, MachineFunction &MF,
    const ReachabilityGraph &Graph) {
  assert(Entries.size() >= 2);

  // Sort the entries to ensure a deterministic build.
  BlockVector SortedEntries = getSortedEntries(Entries);

#ifndef NDEBUG
  for (auto *Block : SortedEntries)
    assert(Block->getNumber() != -1);
  if (SortedEntries.size() > 1) {
    for (auto I = SortedEntries.begin(), E = SortedEntries.end() - 1; I != E;
         ++I) {
      auto ANum = (*I)->getNumber();
      auto BNum = (*(std::next(I)))->getNumber();
      assert(ANum != BNum);
    }
  }
#endif

  // Create a dispatch block which will contain a jump table to the entries.
  MachineBasicBlock *Dispatch = MF.CreateMachineBasicBlock();
  MF.insert(MF.end(), Dispatch);
  Blocks.insert(Dispatch);

  // Add the jump table.
  const auto &TII = *MF.getSubtarget<WebAssemblySubtarget>().getInstrInfo();
  MachineInstrBuilder MIB =
      BuildMI(Dispatch, DebugLoc(), TII.get(WebAssembly::BR_TABLE_I32));

  // Add the register which will be used to tell the jump table which block to
  // jump to.
  MachineRegisterInfo &MRI = MF.getRegInfo();
  Register Reg = MRI.createVirtualRegister(&WebAssembly::I32RegClass);
  MIB.addReg(Reg);

  // Compute the indices in the superheader, one for each bad block, and
  // add them as successors.
  DenseMap<MachineBasicBlock *, unsigned> Indices;
  for (auto *Entry : SortedEntries) {
    auto Pair = Indices.try_emplace(Entry);
    assert(Pair.second);

    unsigned Index = MIB.getInstr()->getNumExplicitOperands() - 1;
    Pair.first->second = Index;

    MIB.addMBB(Entry);
    Dispatch->addSuccessor(Entry);
  }

  // Rewrite the problematic successors for every block that wants to reach
  // the bad blocks. For simplicity, we just introduce a new block for every
  // edge we need to rewrite. (Fancier things are possible.)

  BlockVector AllPreds;
  for (auto *Entry : SortedEntries) {
    for (auto *Pred : Entry->predecessors()) {
      if (Pred != Dispatch) {
        AllPreds.push_back(Pred);
      }
    }
  }

  // This set stores predecessors within this loop.
  DenseSet<MachineBasicBlock *> InLoop;
  for (auto *Pred : AllPreds) {
    auto PredSCCId = Graph.getSCCId(Pred);

    for (auto *Entry : Pred->successors()) {
      if (!Entries.count(Entry))
        continue;
      if (Graph.getSCCId(Entry) == PredSCCId) {
        InLoop.insert(Pred);
        break;
      }
    }
  }

  // Record if each entry has a layout predecessor. This map stores
  // <<loop entry, Predecessor is within the loop?>, layout predecessor>
  DenseMap<PointerIntPair<MachineBasicBlock *, 1, bool>, MachineBasicBlock *>
      EntryToLayoutPred;
  for (auto *Pred : AllPreds) {
    bool PredInLoop = InLoop.count(Pred);
    for (auto *Entry : Pred->successors())
      if (Entries.count(Entry) && Pred->isLayoutSuccessor(Entry))
        EntryToLayoutPred[{Entry, PredInLoop}] = Pred;
  }

  // We need to create at most two routing blocks per entry: one for
  // predecessors outside the loop and one for predecessors inside the loop.
  // This map stores
  // <<loop entry, Predecessor is within the loop?>, routing block>
  DenseMap<PointerIntPair<MachineBasicBlock *, 1, bool>, MachineBasicBlock *>
      Map;
  for (auto *Pred : AllPreds) {
    bool PredInLoop = InLoop.count(Pred);
    for (auto *Entry : Pred->successors()) {
      if (!Entries.count(Entry) || Map.count({Entry, PredInLoop}))
        continue;
      // If there exists a layout predecessor of this entry and this predecessor
      // is not that, we rather create a routing block after that layout
      // predecessor to save a branch.
      if (auto *OtherPred = EntryToLayoutPred.lookup({Entry, PredInLoop}))
        if (OtherPred != Pred)
          continue;

      // This is a successor we need to rewrite.
      MachineBasicBlock *Routing = MF.CreateMachineBasicBlock();
      MF.insert(Pred->isLayoutSuccessor(Entry)
                    ? MachineFunction::iterator(Entry)
                    : MF.end(),
                Routing);
      Blocks.insert(Routing);

      // Set the jump table's register of the index of the block we wish to
      // jump to, and jump to the jump table.
      BuildMI(Routing, DebugLoc(), TII.get(WebAssembly::CONST_I32), Reg)
          .addImm(Indices[Entry]);
      BuildMI(Routing, DebugLoc(), TII.get(WebAssembly::BR)).addMBB(Dispatch);
      Routing->addSuccessor(Dispatch);
      Map[{Entry, PredInLoop}] = Routing;
    }
  }

  for (auto *Pred : AllPreds) {
    bool PredInLoop = InLoop.count(Pred);
    // Remap the terminator operands and the successor list.
    for (MachineInstr &Term : Pred->terminators())
      for (auto &Op : Term.explicit_uses())
        if (Op.isMBB() && Indices.count(Op.getMBB()))
          Op.setMBB(Map[{Op.getMBB(), PredInLoop}]);

    for (MachineBasicBlock *Succ :
         llvm::make_early_inc_range(Pred->successors())) {
      if (!Entries.count(Succ))
        continue;

      assert(
          (!WasmEHPadClone || !Succ->isEHPad()) &&
          "EH pad entries must not be routed through normal dispatch blocks");
      auto *Routing = Map[{Succ, PredInLoop}];
      Pred->replaceSuccessor(Succ, Routing);
    }
  }

  // Create a fake default label, because br_table requires one.
  MIB.addMBB(MIB.getInstr()
                 ->getOperand(MIB.getInstr()->getNumExplicitOperands() - 1)
                 .getMBB());
}

} // end anonymous namespace

char WebAssemblyFixIrreducibleControlFlow::ID = 0;
INITIALIZE_PASS(WebAssemblyFixIrreducibleControlFlow, DEBUG_TYPE,
                "Removes irreducible control flow", false, false)

FunctionPass *llvm::createWebAssemblyFixIrreducibleControlFlow() {
  return new WebAssemblyFixIrreducibleControlFlow();
}

// Test whether the given register has an ARGUMENT def.
static bool hasArgumentDef(unsigned Reg, const MachineRegisterInfo &MRI) {
  for (const auto &Def : MRI.def_instructions(Reg))
    if (WebAssembly::isArgument(Def.getOpcode()))
      return true;
  return false;
}

// Add a register definition with IMPLICIT_DEFs for every register to cover for
// register uses that don't have defs in every possible path.
// TODO: This is fairly heavy-handed; find a better approach.
static void addImplicitDefs(MachineFunction &MF) {
  const MachineRegisterInfo &MRI = MF.getRegInfo();
  const auto &TII = *MF.getSubtarget<WebAssemblySubtarget>().getInstrInfo();
  MachineBasicBlock &Entry = *MF.begin();
  for (unsigned I = 0, E = MRI.getNumVirtRegs(); I < E; ++I) {
    Register Reg = Register::index2VirtReg(I);

    // Skip unused registers.
    if (MRI.use_nodbg_empty(Reg))
      continue;

    // Skip registers that have an ARGUMENT definition.
    if (hasArgumentDef(Reg, MRI))
      continue;

    BuildMI(Entry, Entry.begin(), DebugLoc(),
            TII.get(WebAssembly::IMPLICIT_DEF), Reg);
  }

  // Move ARGUMENT_* instructions to the top of the entry block, so that their
  // liveness reflects the fact that these really are live-in values.
  for (MachineInstr &MI : llvm::make_early_inc_range(Entry)) {
    if (WebAssembly::isArgument(MI.getOpcode())) {
      MI.removeFromParent();
      Entry.insert(Entry.begin(), &MI);
    }
  }
}

bool WebAssemblyFixIrreducibleControlFlow::runOnMachineFunction(
    MachineFunction &MF) {
  LLVM_DEBUG(dbgs() << "********** Fixing Irreducible Control Flow **********\n"
                       "********** Function: "
                    << MF.getName() << '\n');

  ClonedEHPads.clear();

  // Start the recursive process on the entire function body.
  BlockSet AllBlocks;
  for (auto &MBB : MF) {
    AllBlocks.insert(&MBB);
  }

  if (LLVM_UNLIKELY(processRegion(&*MF.begin(), AllBlocks, MF))) {
    // We rewrote part of the function; recompute relevant things.
    MF.RenumberBlocks();
    // Now we've inserted dispatch blocks, some register uses can have incoming
    // paths without a def. For example, before this pass register %a was
    // defined in BB1 and used in BB2, and there was only one path from BB1 and
    // BB2. But if this pass inserts a dispatch block having multiple
    // predecessors between the two BBs, now there are paths to BB2 without
    // visiting BB1, and %a's use in BB2 is not dominated by its def. Adding
    // IMPLICIT_DEFs to all regs is one simple way to fix it.
    addImplicitDefs(MF);
    return true;
  }

  return false;
}
