#!/usr/bin/env python3
"""把一笔口述开销追加到本机文稿目录里的纯文本账本。"""
import datetime
import json
import os
import re
import sys
from decimal import Decimal
from pathlib import Path


def main():
    values = json.load(sys.stdin)
    if not isinstance(values, dict):
        raise ValueError("需要一份 JSON 对象")
    item = values.get("item") or values.get("title") or values.get("description")
    amount = values.get("amount") or values.get("money") or values.get("price")
    if not isinstance(item, str) or not item.strip() or len(item) > 200 or not item.isprintable():
        raise ValueError("缺少有效的开销项目")
    if not isinstance(amount, str) or not re.fullmatch(r"[0-9]{1,10}(?:\.[0-9]{1,2})?", amount):
        raise ValueError("缺少有效的金额")
    amount = Decimal(amount)
    if amount <= 0:
        raise ValueError("金额必须大于零")

    folder = Path.home() / "Documents" / "VoiceInk"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    timestamp = datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M")
    record = f"{timestamp}\t{item.strip()}\t{amount:.2f} 元\n"
    flags = os.O_CREAT | os.O_APPEND | os.O_WRONLY | os.O_NOFOLLOW
    with os.fdopen(os.open(folder / "开销记录.txt", flags, 0o600), "a", encoding="utf-8") as ledger:
        ledger.write(record)


if __name__ == "__main__":
    try:
        main()
    except (ValueError, OSError):
        sys.exit("记账失败，请检查项目、金额和文稿目录的写入权限。")
