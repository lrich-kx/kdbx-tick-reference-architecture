// core/roles.q — the six core roles as fixed argument contracts (tests/resolver/FORMAT.md).
//
// Transcribed from core_args in core/scripts/lib/launch.sh. Each role's dependency arguments name WHAT
// they need (the tickerplant, the rdb tier, every hdb-store), never which instance: the resolver fills
// them from whatever the stack provides, so a component never edits these lines.

// The core flags, derived from their settings as launch.sh's ra_env_compose does
.res.derive[`TLS_FLAG;{[] m:.res.env`TLS_MODE; $[(0<count m)&not m~enlist "0";"-E ",m;""]}];
.res.derive[`PERSIST_FLAG;{[] $[(enlist "0")~.res.env`REALTIME_PERSIST;"-noPersist 1";""]}];

.res.role `name`script`port`args`provides`writes!(
  `TP; "core/src/tick.q"; `TICK_PORT;
  ("-schemaDir";"$SCHEMA_DIR";"-tplogDir";"$TPLOG_DIR";"$PERSIST_FLAG");
  enlist `tickerplant; enlist `TPLOG_DIR);

// The leader RDB owns the end-of-day save and reloads EVERY hdb-store after it (core HDB first, then
// any worker HDBs). It does not wait for them: the reload is a fire-and-forget signal at EOD.
.res.role `name`script`port`args`needs`tiers`writes!(
  `RDB; "core/src/rdb.q"; `RDB_PORT;
  ("-T";"$QUERY_TIMEOUT";"-tplogDir";"$TPLOG_DIR";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR";
   "-role";"leader";"$PERSIST_FLAG");
  (`arg`provides!("-tpPort";`tickerplant);
   `arg`provides`many`wait!("-hdbPort";`$"hdb-store";1b;0b));
  enlist `rdb; enlist `HDB_DIR);

.res.role `name`script`port`args`tiers`provides!(
  `HDB; "core/src/hdb.q"; `HDB_PORT;
  ("-T";"$QUERY_TIMEOUT";"-hdbDir";"$HDB_DIR";"-schemaDir";"$SCHEMA_DIR");
  enlist `hdb; enlist `$"hdb-store");

.res.role `name`script`port`args`needs!(
  `FH; "core/src/fh.q"; `FH_PORT;
  ("-fhDir";"$FH_ANALYTIC_DIR";"-fhTimer";"$FH_TIMER");
  enlist `arg`provides!("-tpPort";`tickerplant));

// The derived tables of samples/enrichments/enrich-sample.q: weatherHeatIndex by registration, and
// energy from the energyRaw/energy pair. A second enrichment producing either is refused.
.res.role `name`script`port`args`needs`produces!(
  `RTE; "core/src/rte.q"; `RTE_PORT;
  ("-schemaDir";"$SCHEMA_DIR";.res.when[`RTE_ENRICH_FILE;("-enrichFile";"$RTE_ENRICH_FILE")]);
  enlist `arg`provides!("-tpPort";`tickerplant);
  `weatherHeatIndex`energy);

// The GW serves REST itself unless something else in the stack provides the REST adapters.
.res.role `name`script`port`args`needs`provides`expose!(
  `GW; "core/src/gw.q"; `GW_PORT;
  ("-analyticsDir";"$ANALYTIC_DIR";
   .res.when[{[i;s] .res.has[s;(enlist `provides)!enlist `$"rest-adapter"]};("-noRest";"1")]);
  (`arg`tier!("-rdbPort";`rdb);
   `arg`tier!("-hdbPort";`hdb));
  enlist `gateway; `public);
