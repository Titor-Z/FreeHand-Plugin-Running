#!/usr/bin/env python3
"""运行时常规验证入口：Zig 单测 + bun 测试。

用法：python3 scripts/verify.py
"""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def run(name: str, command: list[str]) -> bool:
    """运行一个验证步骤并输出结果行；返回是否通过。"""
    print(f"==> {name}: {' '.join(command)}", flush=True)
    result = subprocess.run(command, cwd=ROOT)
    print(f"<== {name}: {'通过' if result.returncode == 0 else '失败'}", flush=True)
    return result.returncode == 0


def main() -> int:
    steps = [
        ("Zig 单测", ["zig", "build", "test"]),
        ("Zig 构建", ["zig", "build"]),
        ("bun 测试", ["bun", "test"]),
    ]
    failures = [name for name, command in steps if not run(name, command)]
    print()
    if failures:
        print(f"验证失败：{'、'.join(failures)}")
        return 1
    print("验证通过：运行时单测与冒烟全部满足。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
