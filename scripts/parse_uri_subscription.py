#!/usr/bin/env python3
"""Backward-compatible wrapper delegating URI subscription parsing to protocols.py."""

import sys
from protocols import cmd_parse_uri


if __name__ == "__main__":
    raise SystemExit(cmd_parse_uri(sys.argv[1:]))
