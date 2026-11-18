// the core RDB already writes HDB_DIR
.comp.core:"2.0.0";
.comp.roles:flip `name`script`port`writes!flip enlist (`W2;"core/src/tick.q";"5903";enlist `HDB_DIR);
