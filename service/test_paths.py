#!/usr/bin/env python3
"""
Unit tests for umlaut_paths path resolution (system install vs bundled layout).
Run from the service/ directory: python3 test_paths.py
"""

import importlib.util
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / 'lib'))
import umlaut_paths as up  # noqa: E402


class TestResolveHelpers(unittest.TestCase):

    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_source_checkout_falls_back_to_system(self):
        # lib/ has no umlaut_daemon.py beside it
        self.assertEqual(up._resolve_install_dir(self.tmp), up._SYSTEM_INSTALL_DIR)

    def test_bundled_layout_uses_own_dir(self):
        (self.tmp / 'umlaut_daemon.py').touch()
        self.assertEqual(up._resolve_install_dir(self.tmp), self.tmp)

    def test_ctl_bundled_beside_daemon(self):
        (self.tmp / 'umlaut').touch()
        self.assertEqual(up._resolve_ctl(self.tmp), self.tmp / 'umlaut')

    def test_ctl_falls_back_to_system(self):
        self.assertEqual(up._resolve_ctl(self.tmp), up._SYSTEM_CTL)

    def test_icons_bundled_one_level_above(self):
        d = self.tmp / 'daemon'; d.mkdir()
        (self.tmp / 'icons').mkdir()
        self.assertEqual(up._resolve_icon_dir(d), self.tmp / 'icons')

    def test_icons_bundled_beside(self):
        (self.tmp / 'icons').mkdir()
        self.assertEqual(up._resolve_icon_dir(self.tmp), self.tmp / 'icons')

    def test_icons_system_install_ignores_parent_icons(self):
        # /usr/local/bin/icons must never be picked up for the system install
        self.assertEqual(up._resolve_icon_dir(up._SYSTEM_INSTALL_DIR), up._SYSTEM_ICON_DIR)

    def test_icons_fallback_when_no_bundle(self):
        self.assertEqual(up._resolve_icon_dir(self.tmp), up._SYSTEM_ICON_DIR)


class TestTestModeFile(unittest.TestCase):

    def test_uses_xdg_runtime_dir(self):
        import os, unittest.mock as m
        tmp = tempfile.mkdtemp(); self.addCleanup(shutil.rmtree, tmp, True)
        with m.patch.dict(os.environ, {'XDG_RUNTIME_DIR': tmp}):
            self.assertEqual(up._resolve_test_mode_file(), Path(tmp) / 'umlaut' / 'test_mode')

    def test_never_world_writable_tmp_flat_file(self):
        self.assertNotEqual(up.TEST_MODE_FILE, Path('/tmp/umlaut_test_mode'))

    def test_fallback_when_runtime_dir_missing(self):
        import os, unittest.mock as m
        with m.patch.dict(os.environ, {'XDG_RUNTIME_DIR': '/nonexistent-xyz'}), \
             m.patch('pathlib.Path.is_dir', return_value=False):
            self.assertEqual(up._resolve_test_mode_file(),
                             Path(f'/tmp/umlaut-{os.getuid()}') / 'umlaut' / 'test_mode')


class TestBundledImport(unittest.TestCase):
    """Copy the bundle layout to a temp dir and import umlaut_paths from there."""

    def test_bundled_copy_resolves_to_itself(self):
        tmp = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, tmp, True)
        d = tmp / 'daemon'; d.mkdir()
        (tmp / 'icons').mkdir()
        shutil.copy(ROOT / 'lib' / 'umlaut_paths.py', d)
        (d / 'umlaut_daemon.py').touch()
        (d / 'umlaut').touch()
        # fresh interpreter, isolated (-I) so nothing leaks from sys.path
        code = (
            "import importlib.util, sys;"
            f"s = importlib.util.spec_from_file_location('up', r'{d / 'umlaut_paths.py'}');"
            "m = importlib.util.module_from_spec(s); s.loader.exec_module(m);"
            "print(m.INSTALL_DIR); print(m.UMLAUT_CTL); print(m.SYSTEM_ICON_DIR);"
            "print(m.DAEMON_SCRIPT); print(m.CONFIG_MGR_SCRIPT)"
        )
        out = subprocess.run([sys.executable, '-I', '-c', code],
                             capture_output=True, text=True, check=True).stdout.split('\n')
        self.assertEqual(out[0], str(d.resolve()))
        self.assertEqual(out[1], str(d.resolve() / 'umlaut'))
        self.assertEqual(out[2], str(tmp.resolve() / 'icons'))
        self.assertEqual(out[3], str(d.resolve() / 'umlaut_daemon.py'))
        self.assertEqual(out[4], str(d.resolve() / 'umlaut_config_manager.py'))


if __name__ == '__main__':
    unittest.main(verbosity=2)
