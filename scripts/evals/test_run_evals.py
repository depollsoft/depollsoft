"""Runner tests use scratch fixtures only. Run with unittest discover -s scripts/evals."""
import json
from pathlib import Path
import subprocess
import tempfile
import unittest

import run_evals
from check_repo_invariants import checked_path, sources


class EvalTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)

    def test_rejects_empty_and_partial_selections(self):
        catalog = self.root / 'cases.json'
        catalog.write_text(json.dumps({'cases': [{'id': 'sample', 'category': 'example'}]}))
        for args in [{'selected_ids': []}, {'selected_ids': ['sample', 'typo']}, {'category': 'typo'}]:
            with self.subTest(args=args), self.assertRaises(ValueError):
                run_evals.run_suite(catalog, **args)
        catalog.write_text('{"cases":[]}')
        with self.assertRaises(ValueError):
            run_evals.run_suite(catalog)

    def test_fixture_paths_cannot_escape_or_use_symlinks(self):
        (self.root / 'link').symlink_to(self.root, target_is_directory=True)
        for name in ['', '.', '..', 'a/../b', '/absolute', r'C:\temp', '.git/config', 'link', 'link/file']:
            with self.subTest(name=name), self.assertRaises(ValueError):
                checked_path(self.root, name)
        self.assertEqual(checked_path(self.root, 'a/file'), self.root / 'a/file')

    def test_source_scan_omits_ignored_builds(self):
        subprocess.run(['git', 'init', '-q'], cwd=self.root, check=True)
        (self.root / '.gitignore').write_text('build/\n')
        (self.root / 'iOS/build').mkdir(parents=True)
        (self.root / 'iOS/build/Generated.swift').touch()
        (self.root / 'iOS/Source.swift').touch()
        self.assertEqual(list(sources(self.root)), ['iOS/Source.swift'])
