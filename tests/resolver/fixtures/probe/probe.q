/ probe.q — calls the GW's .probe.ping every -interval ms (-gwHost is empty on the bash runner)
o:.Q.opt .z.x; h:hopen `$":",(raze o`gwHost),":",first o`gwPort;
.z.ts:{-1 string h(`.probe.ping;::)}; system "t ",first o`interval;
