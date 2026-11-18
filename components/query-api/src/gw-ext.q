// @kind extension
// @name components/query-api/src/gw-ext.q
// @fileoverview Adds the structured query API to the gateway: .api.query, .api.qsql, .api.meta and
// .api.compareWindows, whose registry comes from the schema files and the deployment catalog, since the
// gateway mounts no database. It works with the core's synchronous dispatch and with query-scaling's
// deferred one alike.
// @param [-schemaDir] {string} the schema directories; SCHEMA_DIR when absent
// @env SCHEMA_DIR the schema directories, when -schemaDir is absent
// @see .api.init
// @see components/query-api/README.md

// The GW has root tables of its own (CONNECTIONS), so check the catalog against exactly the
// tables the schema files define
.api.i.before:tables`.;
.main.loadDir["Schema"; $[`schemaDir in key CLI_ARGS; first CLI_ARGS[`schemaDir]; getenv`SCHEMA_DIR]];
.catalog.checkSchemas[(tables`.) except .api.i.before];
system"l ",.ra.path"components/query-api/src/api.q";
system"l ",.ra.path"components/query-api/src/api-cmp.q";
.api.init[];
// Every entry point ends in .kxgw.query and never composes on its result, so a direct call of
// one is a message the deferred-sync GW may suspend (core 1.2.0 .kxgw.addEntryPoint)
.kxgw.addEntryPoint each `.api.query`.api.qsql`.api.meta`.api.compareWindows;
.log.info["Query API installed: .api.query .api.qsql .api.meta .api.compareWindows"];
