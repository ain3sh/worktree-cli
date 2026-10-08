#!/usr/bin/env python3
"""Connect fork creation lifecycle, then append the canonical extensions."""

from pathlib import Path
import sys


root = Path(__file__).resolve().parents[2]
path = Path(sys.argv[1])
header = """# ============================================================================
# FORK EXTENSIONS (extensions/standalone-extras.sh)
# ============================================================================

"""
bundle = path.read_text().split(header, 1)[0]
start = bundle.index('  local hook_status="disabled"\n')
start = bundle.rfind("  #", 0, start)
end = bundle.index('\n  echo ""\n  log_info "Worktree created:', start)
bundle = bundle[:start] + """  # Carry changes, repair dependencies, run repository setup, then verify.
  local hook_status="disabled"
  if ! _gtr_ext_post_create "$worktree_path" "$skip_hooks"; then
    log_error "Created worktree, but initialization failed: $worktree_path"
    exit 1
  fi
""" + bundle[end:]
extensions = (root / "extensions/standalone-extras.sh").read_text().split("\n", 1)[1]
path.write_text(bundle.rstrip() + "\n\n" + header + extensions + '\n# Run main\nmain "$@"\n')
