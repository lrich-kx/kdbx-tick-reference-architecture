// components/query-api/roles.q — no processes of its own (tests/resolver/FORMAT.md).
// hooks.sh only attaches src/gw-ext.q to the GW; schemas and placement come from core settings.

.res.ext `select`files!(enlist[`name]!enlist `GW; enlist "components/query-api/src/gw-ext.q");
