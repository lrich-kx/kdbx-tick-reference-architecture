# tests/resolver/live-lib.sh — shared by the live suites (promote-live.sh, scale-live.sh): the check that counts
# failures. Source after setting HERE, RA_HOME, Q.

fails=0
check() { if [ "$1" = 0 ]; then echo "  ok    $2"; else echo "  FAIL  $2"; fails=$((fails+1)); fi; }
