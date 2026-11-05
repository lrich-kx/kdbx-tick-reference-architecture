// @kind script
// @name tests/resolver/fixtures/probe/probe.q
// @fileoverview Calls the gateway's .probe.ping every -interval ms and prints the answer.
// @param -gwPort {long} the gateway's port
// @needs gateway
// @param [-gwHost] {string} the gateway's host; empty on the bash runner
// @param -interval {long} the interval, in milliseconds

o:.Q.opt .z.x; h:hopen `$":",(raze o`gwHost),":",first o`gwPort;
.z.ts:{-1 string h(`.probe.ping;::)}; system "t ",first o`interval;
