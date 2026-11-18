// A computed default whose function fails.
.comp.name:`$"default-error"; .comp.core:"2.0.0";
.comp.defaults:(enlist `PROBE_DIR)!enlist {[] .res.env[`HDB_DIR],1};
