// components/batch-ingest/component.q — manifest (pure data, one definition per line)
//
// Batch ingest: load historical structured data from delimited files straight into date
// partitions (bypassing the tickerplant) and make it visible to the running HDBs through
// their reload hooks. One-shot processes only; no change to any core process.
.comp.name:`$"batch-ingest";
.comp.requires:`symbol$();
.comp.processes:`symbol$();
.comp.overrides:`symbol$();
.comp.extends:`symbol$();
.comp.env:`RELOAD_CONCURRENCY`RELOAD_STAGGER_SECS;
.comp.tiers:`symbol$();
.comp.version:"0.1.0";
.comp.core:"1.0.0";
.comp.modules:`symbol$();

// Settings (component.env keeps a copy for launch.sh), read by scripts/reload-hdb.sh after a load
.comp.defaults[`RELOAD_CONCURRENCY]:"2";             // HDBs refreshed at once
.comp.defaults[`RELOAD_STAGGER_SECS]:"0";            // pause between reload launches, to smooth the I/O ramp

// ---- contract (ADDONS.md): none. batch-load.sh and reload-hdb.sh are run on demand, not by the stack ----
