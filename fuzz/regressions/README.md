Crashers found by fuzzing, kept as regression inputs. Each file is a raw HTTP
request fed to the relay on stdin. `tests/hardening/run.sh` replays every
file here against the exception-checked build and fails on a signal or hang.
Name format: `NNN-short-description.http`. Optional `NNN-....status` holds the
expected HTTP status code on one line.
