// a second hdb: the core GW needs exactly one
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port`provides!flip enlist (`HDB2;"core/src/hdb.q";"5902";enlist `hdb);
