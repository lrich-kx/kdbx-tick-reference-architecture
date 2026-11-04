// the core RDB already writes HDB_DIR
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port`writes!flip enlist (`W2;"core/src/hdb.q";"5903";enlist `HDB_DIR);
