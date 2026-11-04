// each waits for what the other provides
.comp.core:"1.0.0";
.comp.roles:flip `name`script`port`provides!flip ((`CA;"core/src/hdb.q";"5905";enlist `ca);(`CB;"core/src/hdb.q";"5906";enlist `cb));
.comp.needs:flip `role`arg`provides!flip ((`CA;"-bPort";`cb);(`CB;"-aPort";`ca));
