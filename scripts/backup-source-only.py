#!/usr/bin/env python3
"""Create and push a source-only backup commit without disturbing the worktree.

The backup branch is a chain of snapshot commits.  This script uses a temporary
Git index, so it does not change the checked-out branch, the user's staging
area, or generated files.  It intentionally excludes build outputs and signing
artifacts while retaining source, tests, docs, small fixtures, fonts, and
pipeline scripts.
"""
from __future__ import annotations

import argparse
import os
import subprocess
import sys
import tempfile
from pathlib import Path

BACKUP_REF = 'refs/heads/backup/trailmap-phase1-20261230'
BACKUP_REMOTE_REF = f'origin/{BACKUP_REF.removeprefix("refs/heads/")}'
AUTHOR_NAME = 'Devin'
AUTHOR_EMAIL = '158243242+devin-ai-integration[bot]@users.noreply.github.com'

ROOT_EXCLUDES = [
    ':(exclude)build/**',
    ':(exclude)nul',
    ':(exclude)**/__pycache__/**',
    ':(exclude)**/*.ipa',
    ':(exclude)**/*.xcarchive/**',
    ':(exclude)**/*.p12',
    ':(exclude)**/*.mobileprovision',
    ':(exclude)**/*.pem',
    ':(exclude)**/*.key',
]
ALLOWED_BUILD_PREFIX = 'build/route-search-fixtures/'
FORBIDDEN_SUFFIXES = ('.ipa', '.p12', '.mobileprovision', '.pem', '.key')


def run(args: list[str], *, env: dict[str, str] | None = None, check: bool = True) -> subprocess.CompletedProcess[str]:
    result = subprocess.run(
        ['git', *args],
        cwd=root(),
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if check and result.returncode != 0:
        detail = result.stderr.strip() or result.stdout.strip()
        raise RuntimeError(f"git {' '.join(args)} failed: {detail}")
    return result


def root() -> Path:
    return Path(__file__).resolve().parents[1]


def rev_parse(ref: str) -> str | None:
    result = run(['rev-parse', '--verify', ref], check=False)
    if result.returncode != 0:
        return None
    return result.stdout.strip()


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--message', default='Back up TrailMap source milestone')
    parser.add_argument('--parent', help='parent commit/ref; defaults to the remote backup head or HEAD')
    parser.add_argument('--remote', default='origin')
    parser.add_argument('--branch', default=BACKUP_REF.removeprefix('refs/heads/'))
    parser.add_argument('--no-push', action='store_true')
    args = parser.parse_args()

    repo = root()
    if not (repo / '.git').exists():
        raise RuntimeError(f'{repo} is not a Git checkout')

    parent = args.parent or rev_parse(f'{args.remote}/{args.branch}') or rev_parse('HEAD')
    if not parent:
        raise RuntimeError('could not resolve a backup parent commit')

    with tempfile.TemporaryDirectory(prefix='trailmap-backup-') as temporary:
        index = Path(temporary) / 'index'
        env = os.environ.copy()
        env['GIT_INDEX_FILE'] = str(index)
        env.update({
            'GIT_AUTHOR_NAME': AUTHOR_NAME,
            'GIT_AUTHOR_EMAIL': AUTHOR_EMAIL,
            'GIT_COMMITTER_NAME': AUTHOR_NAME,
            'GIT_COMMITTER_EMAIL': AUTHOR_EMAIL,
        })

        run(['read-tree', parent], env=env)
        run(['add', '-A', '--', '.', *ROOT_EXCLUDES], env=env)
        fixtures = repo / 'build' / 'route-search-fixtures'
        if fixtures.is_dir():
            run(['add', '-f', '--', 'build/route-search-fixtures'], env=env)

        listed = run(['ls-files'], env=env).stdout.splitlines()
        forbidden = []
        for path in listed:
            normalized = path.replace('\\', '/')
            lower = normalized.lower()
            if '__pycache__/' in lower or normalized == 'nul':
                forbidden.append(normalized)
            elif normalized.startswith('build/') and not normalized.startswith(ALLOWED_BUILD_PREFIX):
                forbidden.append(normalized)
            elif lower.endswith(FORBIDDEN_SUFFIXES):
                forbidden.append(normalized)
        if forbidden:
            raise RuntimeError('backup index contains excluded paths: ' + ', '.join(forbidden[:20]))

        tree = run(['write-tree'], env=env).stdout.strip()
        parent_tree = run(['show', '-s', '--format=%T', parent]).stdout.strip()
        if tree == parent_tree:
            print(f'backup already up to date at {parent}')
            return 0

        commit = run(['commit-tree', tree, '-p', parent, '-m', args.message], env=env).stdout.strip()
        if not rev_parse(commit):
            raise RuntimeError('commit-tree did not produce a readable commit')

    if args.no_push:
        print(commit)
        return 0

    remote_ref = f'refs/heads/{args.branch}'
    run(['push', args.remote, f'{commit}:{remote_ref}'])
    remote_head = rev_parse(f'{args.remote}/{args.branch}')
    if remote_head != commit:
        raise RuntimeError(f'remote backup verification failed: expected {commit}, got {remote_head}')
    print(f'pushed {commit} to {args.remote}/{args.branch}')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f'backup-source-only: {error}', file=sys.stderr)
        raise SystemExit(1)
