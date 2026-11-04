// components/batch-ingest/roles.q — contributes nothing to the resolved stack.
// hooks.sh defines no processes and no extensions: batch-load.sh and reload-hdb.sh are run on demand
// by the operator, not started by the stack. (RA_EXT_BATCH is registered by other components' own
// hooks, not here.)
