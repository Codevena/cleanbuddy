"""Remove a directory relative to a pinned, allowlisted parent descriptor."""
import os
from pathlib import Path
import shutil
import sys


DIRECTORY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


def enter_directory(parts):
    directory = os.open("/", DIRECTORY)
    try:
        for part in parts:
            child = os.open(part, DIRECTORY, dir_fd=directory)
            os.close(directory)
            directory = child
        os.fchdir(directory)
    finally:
        os.close(directory)


def protects_root(target_stat, physical_roots):
    for root in physical_roots:
        for protected in (root, *root.parents):
            try:
                if os.path.samestat(target_stat, protected.stat()):
                    return True
            except FileNotFoundError:
                continue
    return False


def remove_directory(raw, configured_roots):
    path = Path(raw)
    if not path.is_absolute() or any(token in raw for token in ("..", "\n", "\t")):
        raise ValueError("unsafe path")
    if not shutil.rmtree.avoids_symlink_attacks:
        raise ValueError("descriptor-safe removal unavailable")

    roots = [Path(r) for r in configured_roots if Path(r).is_absolute()]
    physical_roots = {root: root.resolve() for root in roots}
    for root in sorted(roots, key=lambda item: len(item.parts), reverse=True):
        if root == Path("/") or root not in path.parents:
            continue
        relative = path.relative_to(root)
        physical = physical_roots[root] / relative
        if any(physical == allowed or physical in allowed.parents for allowed in physical_roots.values()):
            raise ValueError("protected root")
        # Resolve only the configured root (e.g. macOS /var). From there all
        # target components must be directories and must never follow symlinks.
        enter_directory(physical.parent.parts[1:])
        if protects_root(os.stat(physical.name, follow_symlinks=False), physical_roots.values()):
            raise ValueError("protected root")
        shutil.rmtree(physical.name)
        return
    raise ValueError("outside allowed roots")


if __name__ == "__main__":
    try:
        remove_directory(sys.argv[1], sys.argv[2:])
    except (OSError, ValueError, RuntimeError):
        sys.exit("safe_rm: directory removal refused or failed")
