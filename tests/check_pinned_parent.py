"""Observe the deletion boundary without deleting a directory."""
from pathlib import Path
import os
import runpy
import sys
from unittest.mock import patch


root = Path(sys.argv[1])
parent = root / "ordinary" / "project"
target = parent / "node_modules"
target.mkdir(parents=True)
helper = Path(__file__).resolve().parents[1] / "lib" / "remove_directory.py"
remove_directory = runpy.run_path(str(helper))["remove_directory"]
with patch("shutil.rmtree") as remove_tree:
    remove_tree.avoids_symlink_attacks = True
    remove_directory(str(target), [str(root)])
    remove_tree.assert_called_once_with("node_modules")
    assert os.path.samefile(".", parent)
    alias = parent / "NODE_MODULES"
    if alias.exists() and alias.samefile(target):
        try:
            remove_directory(str(alias), [str(root), str(target)])
        except ValueError:
            pass
        else:
            raise AssertionError("configured root reached deletion under equivalent name")
        assert remove_tree.call_count == 1
