// writes names a setting that does not end in _DIR, so it is not a shared directory's setting
.comp.core:"2.0.0";
.comp.defaults:(enlist `SPOOL_PATH)!enlist "/tmp/spool";
.comp.roles:flip `name`script`port`writes!flip enlist (`W3;"core/src/tick.q";"5905";enlist `SPOOL_PATH);
