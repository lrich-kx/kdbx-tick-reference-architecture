// @kind extension
// @name components/intraday-writedown/src/gw-ext.q
// @fileoverview Adds the idb tier to the gateway, so .kxgw.query[`idb;...] and `all reach the IDB.
// @param -idbPort {long} the IDB's port
// @needs idb
// @param [-idbHost] {string} the IDB's host; localhost when absent
// @see .kxgw.addTier

.kxgw.addTier[`idb; "IDB_"; $[`idbHost in key CLI_ARGS; CLI_ARGS[`idbHost]; ()]; CLI_ARGS[`idbPort]];
