import json
import os
import sqlite3
import sys

# 梗库位置：优先读环境变量 AILIFE_MEMEDB，不写死本机路径
DB = os.environ.get(
    "AILIFE_MEMEDB",
    os.path.expanduser(
        os.path.join("~", ".dsh", "profiles", "desktop", "node_modules",
                     "dsh-memewiki", "data", "memes.db")
    ),
)


def main() -> None:
    text = sys.argv[1] if len(sys.argv) > 1 else ""
    if not text.strip():
        print(json.dumps({"hit": False}, ensure_ascii=False))
        return

    try:
        con = sqlite3.connect(f"file:{DB}?mode=ro", uri=True)
        cur = con.cursor()
        # 消息里包含某个词条名 → 取最长的那个（越长越具体）
        row = cur.execute(
            """
            select title, usage, origin
            from memes
            where length(title) >= 2 and ? like '%' || title || '%'
            order by length(title) desc
            limit 1
            """,
            (text,),
        ).fetchone()
        con.close()
    except Exception as exc:  # 查不到不算错，静默返回
        print(json.dumps({"hit": False, "err": str(exc)}, ensure_ascii=False))
        return

    if not row:
        print(json.dumps({"hit": False}, ensure_ascii=False))
        return

    title, usage, origin = row
    usage = (usage or "").replace("\n", " ").strip()
    origin = (origin or "").replace("\n", " ").strip()
    print(
        json.dumps(
            {"hit": True, "title": title, "usage": usage[:120], "origin": origin[:60]},
            ensure_ascii=False,
        )
    )


if __name__ == "__main__":
    main()
