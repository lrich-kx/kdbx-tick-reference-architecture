// a hand-written .comp.env: the settings a process reads are @env lines in its files
.comp.core:"1.0.0";
.comp.env:flip `file`settings!flip enlist ("./x.q";enlist `LOG_LEVEL);
