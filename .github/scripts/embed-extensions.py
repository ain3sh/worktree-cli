#!/usr/bin/env python3
"""Connect fork creation lifecycle, then append the canonical extensions."""

from pathlib import Path
import re
import sys


root = Path(__file__).resolve().parents[2]
path = Path(sys.argv[1])
header = """# ============================================================================
# FORK EXTENSIONS (extensions/standalone-extras.sh)
# ============================================================================

"""
bundle = path.read_text().split(header, 1)[0]
# Both supported upstream generations keep this block immediately before the
# success output, but the newer hook dispatcher reports an actual status.
hook_block = re.compile(
    r'^  # Run post-create hooks \(unless --no-hooks\)\n'
    r'(?:  # [^\n]*\n)*'
    r'  local (hook_status|_gtr_hook_status)="disabled"\n'
    r'(?:(?!^}).)*?'
    r'(?=^  (?:echo ""\n  )?log_info "Worktree created:)',
    re.MULTILINE | re.DOTALL,
)
matches = list(hook_block.finditer(bundle))
if len(matches) != 1:
    sys.exit(f"Expected one supported upstream create hook block; found {len(matches)}")
match = matches[0]
modern_status = (
    '  local _gtr_hook_status="$hook_status"\n'
    if match.group(1) == "_gtr_hook_status"
    else ""
)
bundle = bundle[:match.start()] + """  # Carry changes, repair dependencies, run repository setup, then verify.
  local hook_status="disabled"
  if ! _gtr_ext_post_create "$worktree_path" "$skip_hooks"; then
    log_error "Created worktree, but initialization failed: $worktree_path"
    exit 1
  fi

""" + modern_status + bundle[match.end():]
extensions = (root / "extensions/standalone-extras.sh").read_text().split("\n", 1)[1]
path.write_text(bundle.rstrip() + "\n\n" + header + extensions + """
# Keep upstream's config safety gate for normal command invocations.
if declare -F _gtr_config_check >/dev/null && [ "${1:-}" != "init" ]; then
  _gtr_config_check || exit 1
fi
main "$@"
""")
