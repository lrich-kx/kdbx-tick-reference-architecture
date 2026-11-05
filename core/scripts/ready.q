// core/scripts/ready.q — one readiness check of a q instance: a `ready (`q;expr) row (ADDONS.md).
//
//   q core/scripts/ready.q -port <port> -expr "<q expression>" [-host h] [-timeout ms] -q
//
// Asks the instance on host:port (default localhost) for expr and exits 0 when it answers 1b, otherwise 1: it is
// not listening, the expression signals, or it answers anything else. The bash runner runs it after start-up,
// Compose as a healthcheck and Helm as a readiness probe, so all three check the same thing. TLS_MODE and TLS_HOST
// are honoured as every RA process honours them (core/utils/tls.q). Standalone: it does not load main.q.
o:.Q.opt .z.x;
if[not all `port`expr in key o; -2 "usage: q ready.q -port P -expr E [-host h] [-timeout ms]"; exit 2];
CLI_ARGS:o;
system "l ",(-7_string .z.f),"../utils/tls.q";
t:$[`timeout in key o; "J"$first o`timeout; 2000];
h:@[hopen; (.tls.dial[$[`host in key o; first o`host; "localhost"]; first o`port]; t); {0Ni}];
if[null h; exit 1];
exit `int$not 1b~@[h; " " sv o`expr; {0b}];
