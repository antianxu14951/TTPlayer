"""P4 动漫模块验证：XPath/JSONPath 规则、分集解析、地址提取。"""
from __future__ import annotations

import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
sys.path.insert(0, ROOT)

from core.anime.resolver import extract_from_html  # noqa: E402
from core.anime.rule import AnimeRule  # noqa: E402
from core.anime.service import AnimeService  # noqa: E402
from core.anime.strategy import (  # noqa: E402
    chapters, parse_api_chapters, parse_api_search,
    parse_xpath_chapters, parse_xpath_search, search as parse_search,
)
from core.media.models import MediaItem  # noqa: E402


def main() -> int:
    rule = AnimeRule.from_dict({
        "api": "2", "name": "233dm", "baseURL": "https://www.233dm.cc",
        "searchURL": "https://www.233dm.cc/vs.html?wd=@keyword",
        "searchList": "//div[@class='movie-ul']/div",
        "searchName": "//div[@class='title']",
        "searchResult": "//a",
        "chapterRoads": "//div[@class='tab-content']/div",
        "chapterResult": "//a",
    })
    search_page = (
        "<div class='movie-ul'>"
        "<div><div class='title'>葬送的芙莉莲</div><a href='/detail/1.html'>详情</a></div>"
        "<div><div class='title'>其他番剧</div><a href='/detail/2.html'>详情</a></div>"
        "</div>"
    )
    items = parse_xpath_search(search_page, rule)
    assert len(items) == 2 and items[0].title == "葬送的芙莉莲"
    assert items[0].payload["detail_url"] == "https://www.233dm.cc/detail/1.html"
    print("xpath search: OK")

    chapter_page = (
        "<div class='tab-content'><div>"
        "<a href='/play/1.html'>第1集</a><a href='/play/2.html'>第2集</a>"
        "</div></div>"
    )
    eps = parse_xpath_chapters(chapter_page, rule, items[0])
    assert [e.title for e in eps] == ["第1集", "第2集"]
    assert eps[0].url == "https://www.233dm.cc/play/1.html"
    print("xpath chapters: OK")

    api_rule = AnimeRule.from_dict({
        "name": "api", "api": "5", "baseURL": "https://api.example.com",
        "searchMode": "api", "chapterMode": "api",
        "searchApiConfig": {
            "listPath": "$.list", "namePath": "$.title",
            "sourcePath": "$.id", "sourceTemplate": "/detail/@id",
        },
        "chapterApiConfig": {
            "type": "nested", "roadsPath": "$.roads", "episodesPath": "$.episodes",
            "episodeUrlPath": "$.url", "episodeNamePath": "$.name",
        },
    })
    api_items = parse_search({"list": [{"title": "芙莉莲", "id": "42"}]}, api_rule)
    assert api_items[0].payload["detail_url"] == "https://api.example.com/detail/42"
    api_eps = chapters(
        {"roads": [{"episodes": [{"url": "/p/1.m3u8", "name": "第1集"}]}]},
        api_rule, api_items[0],
    )
    assert api_eps[0].url == "https://api.example.com/p/1.m3u8"
    print("api nested: OK")

    delim_rule = AnimeRule.from_dict({
        "name": "delim", "baseURL": "https://x", "chapterMode": "api",
        "chapterApiConfig": {"type": "delimited", "roadsPath": "$.play_url"},
    })
    delim_eps = parse_api_chapters(
        {"play_url": "第1集$http://x/1.m3u8#第2集$http://x/2.m3u8"}, delim_rule, items[0]
    )
    assert len(delim_eps) == 2
    print("api delimited: OK")

    imported = AnimeService.import_rules([
        {"api": "2", "name": "源A", "baseURL": "https://a"},
        {"api": "2", "name": "源B", "baseURL": "https://b"},
    ])
    assert [r["name"] for r in imported] == ["源A", "源B"]
    print("rule import: OK")

    page = '<script>player.src="https://cdn.site.com/v/index.m3u8"</script>'
    found = extract_from_html(page, "https://site.com/play/1.html")
    assert found == ["https://cdn.site.com/v/index.m3u8"]
    print("resolver extract: OK")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
