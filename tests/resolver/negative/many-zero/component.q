// a second tickerplant: the core RDB needs exactly one (rdb.q's -tpPort is a {long})
.comp.core:"2.0.0";
.comp.roles:flip `name`script`port`provides!flip enlist (`TP2;"core/src/tick.q";"5902";enlist `tickerplant);
