"""Lifecycle-script contract checks that need no running stack.

The bash launcher these tests once covered (core/scripts/lib/launch.sh) is gone: the resolver computes the
stack and core/scripts/stack.sh runs it, with startup.sh, shutdown.sh, restart.sh and monitor.sh as wrappers.
What a running stack must do is tested live (tests/resolver/bash-runner-live.sh: [UP], [BUSY], down with nothing
installed, -n) and by the resolver's negative cases (tests/resolver/negative.sh: deploy and _* not attachable,
requires cycles). This file keeps the checks that run anywhere in seconds:

  * every lifecycle script parses under bash
  * the wrappers refuse bad arguments before anything resolves or starts
  * stack.sh refuses a scale that is not a positive whole number
  * mcp.sh requires an action
  * the resolver warns about a scale when nothing in the stack scales (skipped without q)
"""
import os
import pathlib
import shutil
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / 'core/scripts'


def run(cmd, **kw):
    return subprocess.run([str(c) for c in cmd], cwd=kw.pop('cwd', ROOT), stdin=subprocess.DEVNULL,
                          capture_output=True, text=True, timeout=kw.pop('timeout', 60), **kw)


def q_binary():
    q = os.environ.get('Q') or shutil.which('q') or str(pathlib.Path.home() / '.kx/bin/q')
    return q if pathlib.Path(q).exists() else None


class ScriptSyntax(unittest.TestCase):
    def test_every_lifecycle_script_parses_under_bash(self):
        scripts = sorted(SCRIPTS.glob('*.sh')) + sorted(ROOT.glob('components/*/scripts/*.sh'))
        self.assertTrue(scripts)
        for s in scripts:
            with self.subTest(script=str(s.relative_to(ROOT))):
                r = run(['bash', '-n', s])
                self.assertEqual(r.returncode, 0, r.stderr)


class WrapperArguments(unittest.TestCase):
    """Each refusal happens before the wrapper hands over to stack.sh, so nothing resolves or starts."""

    def test_startup_refuses_an_extra_argument(self):
        r = run(['bash', SCRIPTS / 'startup.sh', 'extra'])
        self.assertEqual(r.returncode, 1)
        self.assertIn('Unexpected argument', r.stderr)

    def test_startup_refuses_an_unknown_option(self):
        r = run(['bash', SCRIPTS / 'startup.sh', '-z'])
        self.assertEqual(r.returncode, 1)

    def test_shutdown_refuses_an_extra_argument(self):
        r = run(['bash', SCRIPTS / 'shutdown.sh', 'extra'])
        self.assertEqual(r.returncode, 1)
        self.assertIn('Unexpected argument', r.stderr)

    def test_restart_needs_a_name(self):
        r = run(['bash', SCRIPTS / 'restart.sh'])
        self.assertEqual(r.returncode, 1)
        self.assertIn('Usage', r.stderr)

    def test_restart_takes_one_name(self):
        r = run(['bash', SCRIPTS / 'restart.sh', 'RDB', 'HDB'])
        self.assertEqual(r.returncode, 1)
        self.assertIn('Only one instance name', r.stderr)

    def test_restart_refuses_an_unknown_option(self):
        r = run(['bash', SCRIPTS / 'restart.sh', 'RDB', '-z'])
        self.assertEqual(r.returncode, 1)
        self.assertIn('Unknown option', r.stderr)

    def test_monitor_refuses_an_unknown_option(self):
        r = run(['bash', SCRIPTS / 'monitor.sh', '-z'])
        self.assertEqual(r.returncode, 1)


class StackArguments(unittest.TestCase):
    def test_scale_must_be_a_positive_whole_number(self):
        for m in ('0', '01', 'abc', '-1', ''):
            with self.subTest(m=m):
                r = run(['bash', SCRIPTS / 'stack.sh', 'up', '-m', m])
                self.assertEqual(r.returncode, 2, r.stderr)
                self.assertIn('positive whole number', r.stderr)

    def test_unknown_action_prints_the_usage(self):
        r = run(['bash', SCRIPTS / 'stack.sh', 'launch'])
        self.assertEqual(r.returncode, 2)
        self.assertIn('Usage: stack.sh', r.stderr)

    def test_relative_env_file_is_resolved_against_the_callers_directory(self):
        with tempfile.TemporaryDirectory() as d:
            r = run(['bash', SCRIPTS / 'stack.sh', 'print', '-e', 'no-such.env'], cwd=d)
            self.assertEqual(r.returncode, 1)
            self.assertIn('Config file not found: no-such.env', r.stderr)


class McpScript(unittest.TestCase):
    def test_mcp_sh_requires_an_action(self):
        mcp = ROOT / 'components/mcp/scripts/mcp.sh'
        for args in ([], ['launch']):
            with self.subTest(args=args):
                r = run(['bash', mcp] + args)
                self.assertEqual(r.returncode, 1)
                self.assertIn('Usage:', r.stderr)


class ResolverScale(unittest.TestCase):
    def test_scale_with_nothing_to_scale_warns(self):
        q = q_binary()
        if not q:
            self.skipTest('q is not installed')
        r = run([q, SCRIPTS / 'resolve.q', '-show', '-scale', '2'])
        self.assertEqual(r.returncode, 0, r.stderr[-400:])
        self.assertIn('-scale 2 has no effect: no role in this stack scales', r.stderr)


if __name__ == '__main__':
    unittest.main(verbosity=2)
