#!/bin/sh
# Makes the SymPy environment that Quod's Settings would make, but with the Python version asked for: setup_test_python.sh 3.9
# Replaces the one there is, so it is meant for a Mac that only runs tests.
set -eu
want="$1"
if [ -z "${CI:-}" ]; then echo "This replaces Quod's own SymPy environment. Set CI=1 if that is meant."; exit 1; fi
python=python3
[ "$want" = 3.9 ] && python=/usr/bin/python3
found=$("$python" -c 'import sys; print("%d.%d" % sys.version_info[:2])')
[ "$found" = "$want" ] || { echo "$python is Python $found, not $want."; exit 1; }
venv="$HOME/Library/Application Support/Quod/sympy-venv"
mkdir -p "$(dirname "$venv")"
"$python" -m venv --clear "$venv"
"$venv/bin/python3" -m pip install --quiet --disable-pip-version-check -r "$(dirname "$0")/../Sources/QuodCore/Resources/sympy-requirements.txt"
"$venv/bin/python3" -c 'import sys, sympy, numpy, matplotlib; print("Python", sys.version.split()[0], "SymPy", sympy.__version__, "NumPy", numpy.__version__, "Matplotlib", matplotlib.__version__)'
