#!/usr/bin/env python3
"""Cases for `tests-uncovered-module` reading shell and PowerShell suites as test corpus.

A repo whose behaviour is a running container tests it end to end with a script, so a script
suite in a test location is evidence like any other test -- by the same bar: a filename claim
or a symbol the module defines, never a passing mention of its path. Split from
test_standards_tests.py, whose fixtures it reuses, to keep each file one subject.

Run: pytest test_standards_tests_scripts.py
"""

from __future__ import annotations

import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

from test_standards_tests import MODULE, covered, repo, write  # noqa: E402


def test_a_shell_test_claiming_the_module_by_filename_covers_it():
    """An end-to-end suite in shell is a test suite (2026-12-19): the WordPress template's
    generator script was exercised by its smoke test on every CI run and still reported
    uncovered, because only source-language files were read as tests."""
    with repo() as root:
        write(root, "docker/fixture-gen.php", MODULE)
        write(root, "tests/fixture-gen.test.sh", 'grep -q "DB_USER" out.php || fail "no DB_USER"\n')
        assert covered(root) == []


def test_a_shell_test_naming_a_symbol_covers_the_module():
    with repo() as root:
        write(root, "lib/fixturemod.php", MODULE)
        write(root, "tests/run.sh", 'php -r \'require "lib/fixturemod.php"; fixture_render_thing("x");\'\n')
        assert covered(root) == []


def test_a_shell_test_only_mentioning_the_path_does_not_cover_it():
    """The evidence bar is the same as for any other test: a passing mention is not coverage."""
    with repo() as root:
        write(root, "lib/fixturemod.php", MODULE)
        write(root, "tests/smokefixture.sh", "# also runs lib/fixturemod.php at start-up\n")
        assert [v.path.name for v in covered(root)] == ["fixturemod.php"]


def test_a_shell_script_outside_the_suite_is_not_a_test():
    """`scripts/deploy.sh` naming a module's function is a caller, not a test of it."""
    with repo() as root:
        write(root, "lib/fixturemod.php", MODULE)
        write(root, "scripts/fixturedeploy.sh", "php -r 'fixture_render_thing(\"x\");'\n")
        assert [v.path.name for v in covered(root)] == ["fixturemod.php"]
