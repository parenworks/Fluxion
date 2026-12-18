;;;; Standalone Lattice API. Keep the existing symbols when loading Fluxion.

(defpackage #:fluxion.cells
  (:use #:cl)
  (:nicknames #:fluxion.lattice)
  (:export
   #:graph #:make-graph #:current-graph #:with-graph #:graph-of #:graph-mismatch
   #:graph-epoch #:cell-version #:cell-changed-at #:cell-verified-at #:cell-snapshot
   #:with-reactive-trace #:trace-events #:trace-truncated-p #:trace-dot
   #:resource-scope #:make-resource-scope #:on-dispose #:dispose #:disposed-p
   #:effect #:make-effect
   #:cell #:make-cell #:cell-value #:cell-name #:cell-watchers #:cell-test
   #:watch #:unwatch #:connect #:disconnect
   #:*pending-events* #:collect-event #:collect-events #:drain-pending-events
   #:computed-cell #:make-computed #:recompute #:computed-dependencies
   #:propagator #:make-propagator #:fire-propagator #:remove-propagator
   #:propagator-name #:propagator-inputs #:propagator-outputs
   #:constraint #:make-constraint #:constraint-name
   #:constraint-network #:make-constraint-network #:solve-constraints
   #:constraint-conflict #:conflict-cell #:conflict-rule #:conflict-expected #:conflict-proposed
   #:constraint-nonconvergence #:constraint-reason #:constraint-iterations #:constraint-cells
   #:with-transaction #:*implicit-transactions* #:cell-height
   #:cell-watcher #:make-cell-watcher #:*cell-lock* #:with-cell-lock
   #:propagation-limit-exceeded #:propagation-limit-rounds
   #:propagation-limit-remaining #:*max-propagation-rounds*
   #:rational-too-large-p))
