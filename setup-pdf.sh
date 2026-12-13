#!/usr/bin/env bash
# Sets up .pdf-venv next to this script; with --check, only reports whether it
# works (exit 0) without changing anything.
#
# The PDF libraries are pinned to Python 3.14: onnxruntime (needed by
# pymupdf-layout for PDF-to-Markdown layout analysis) ships wheels up to
# CPython 3.14 and none for 3.15+, so a venv built with the system Python
# stops being installable after a Fedora Python upgrade. The interpreter is
# $PRISM_PDF_PYTHON if set, else /usr/bin/python3.14 if present, else the
# first python3.14 on PATH. None found: exit 3 (the installers offer to
# dnf-install Fedora's python3.14, then retry).
#
# A venv's packages live in lib/pythonX.Y for the Python that built it, so a
# stranded one (built for another Python), a missing one, and one whose
# packages don't import are all rebuilt. The new venv is built beside the old
# one and swapped in only once it works, so a failed download leaves the old
# venv exactly as it was.
set -euo pipefail
DIR="$(dirname "$(readlink -f "$0")")"
VENV="$DIR/.pdf-venv"

PY="${PRISM_PDF_PYTHON:-}"
if [[ -z $PY && -x /usr/bin/python3.14 ]]; then PY=/usr/bin/python3.14; fi
if [[ -z $PY ]]; then PY=$(command -v python3.14 || true); fi
if [[ -z $PY || ! -x $PY ]]; then
    if [[ ${1:-} == --check ]]; then exit 1; fi
    echo "Prism's PDF libraries need Python 3.14 (onnxruntime has no wheels for Python 3.15+), and no python3.14 was found." >&2
    echo "Install Fedora's with: sudo dnf install python3.14" >&2
    echo "Or put any python3.14 on PATH, or set PRISM_PDF_PYTHON to one." >&2
    exit 3
fi

want_version() {
    env -u PYTHONHOME -u PYTHONPATH "$PY" -c 'import sys; print(f"{sys.version_info.major}.{sys.version_info.minor}")'
}

# The Python minor version a venv was built for, from pyvenv.cfg or, failing
# that, its lib directory. Empty when neither says.
venv_version() {
    local v=""
    if [[ -f $VENV/pyvenv.cfg ]]; then
        v=$(sed -n 's/^version[[:space:]]*=[[:space:]]*\([0-9]*\.[0-9]*\).*/\1/p' "$VENV/pyvenv.cfg" | head -n 1 || true)
    fi
    if [[ -z $v ]]; then
        local d
        for d in "$VENV"/lib/python*; do
            if [[ -d $d ]]; then
                v=$(basename "$d" | sed 's/^python//')
                break
            fi
        done
    fi
    printf '%s' "$v"
}

healthy() {
    [[ -x $VENV/bin/python ]] || return 1
    [[ $(venv_version) == "$(want_version)" ]] || return 1
    env -u PYTHONHOME -u PYTHONPATH "$VENV/bin/python" \
        -c 'import pdf2docx, pymupdf, pymupdf4llm' >/dev/null 2>&1
}

if [[ ${1:-} == --check ]]; then
    healthy && exit 0 || exit 1
fi

install_packages() {  # $1: the venv to install into
    env -u PYTHONHOME -u PYTHONPATH "$1/bin/python" \
        -m pip install -r "$DIR/requirements-pdf.txt"
}

if healthy; then
    echo "PDF libraries are already set up for Python $(want_version); refreshing the pinned packages..."
    install_packages "$VENV"
    exit 0
fi

have=$(venv_version)
if [[ -n $have && $have != "$(want_version)" ]]; then
    echo "Rebuilding the PDF venv (built for Python $have; using $PY, Python $(want_version); downloads ~450 MB from PyPI)..."
elif [[ -n $have ]]; then
    echo "Rebuilding the PDF venv (built for Python $have but not working; downloads ~450 MB from PyPI)..."
else
    echo "Setting up the PDF libraries with $PY (downloads ~450 MB from PyPI)..."
fi

build=$(mktemp -d "$DIR/.pdf-venv.build.XXXXXX")
old=""
cleanup() {
    if [[ -n $build && -d $build ]]; then rm -rf -- "$build"; fi
    # Swapped but not finished replacing it: put the old venv back.
    if [[ -n $old && -d $old && ! -e $VENV ]]; then mv "$old" "$VENV"; fi
    :
}
trap cleanup EXIT

env -u PYTHONHOME -u PYTHONPATH "$PY" -m venv "$build"
install_packages "$build"
env -u PYTHONHOME -u PYTHONPATH "$build/bin/python" \
    -c 'import pdf2docx, pymupdf, pymupdf4llm'

if [[ -e $VENV || -L $VENV ]]; then
    old=$(mktemp -d "$DIR/.pdf-venv.old.XXXXXX")
    rmdir "$old"  # free the name: mv into an existing directory would nest inside it
    mv "$VENV" "$old"
fi
mv "$build" "$VENV"
build=""
if [[ -n $old ]]; then rm -rf -- "$old"; old=""; fi
trap - EXIT
echo "PDF libraries ready."
