// components/query-api/component.q — manifest (pure data, one definition per line)
//
// Structured query API on the gateway: validated, schema-aware query building (.api.query), a
// read-only q-SQL passthrough with a parse-tree allowlist (.api.qsql), table metadata
// (.api.meta) and two-window comparison (.api.compareWindows). Safe to expose to non-q callers
// (REST adapters, the MCP server, applications). Placement comes from the core catalog.
.comp.name:`$"query-api";
.comp.requires:`symbol$();
.comp.processes:`symbol$();
.comp.overrides:`symbol$();
.comp.extends:enlist `GW;
.comp.env:`symbol$();
.comp.tiers:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();

// ---- contract (ADDONS.md): one extension of the GW; schemas and placement come from core settings ----
.comp.extend:flip `role`load!flip enlist (`GW; enlist "components/query-api/src/gw-ext.q");
