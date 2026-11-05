# Stored references

One file per stack in `stacks.sh`: `NAME <TAB> ENV <TAB> CMD`, one line per instance, lists joined with
`\x1f`, this checkout's path written as `$RA_HOME/` (ADDONS.md § Reference). They were first captured from the bash
launcher, which is retired; they are now the reference that `run.sh` compares each resolved `stack.tsv`
against, through `compare.q`. A change to a command line fails `run.sh` until the reference is updated on
purpose, in the same commit, with the changed lines listed in its message.
