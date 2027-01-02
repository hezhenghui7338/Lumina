from __future__ import annotations

import asyncio

import httpx
import pytest

from lumina_core import book_titles
from lumina_core.api import routes
from lumina_core.book_titles import _match_chinese_edition
from lumina_core.config import Settings
from lumina_core.db.repos import BookRepo
from lumina_core.main import create_app


def test_catalog_requires_matching_work_author_and_chinese_edition():
    work = {
        "title": "Pride and Prejudice",
        "author_name": ["Jane Austen"],
        "editions": {"docs": [
            {"key": "/books/OL123M", "title": "傲慢与偏见", "language": ["eng"]},
            {"key": "/books/OL456M", "title": "傲慢与偏见", "language": ["chi"]},
        ]},
    }
    assert _match_chinese_edition({"docs": [work]}, "Pride & Prejudice", "Jane Austen") is None
    assert _match_chinese_edition({"docs": [work]}, "Pride and Prejudice", "Other Author") is None
    assert _match_chinese_edition({"docs": [work]}, "Pride and Prejudice", "Jane Austen") == (
        "傲慢与偏见", "https://openlibrary.org/books/OL456M"
    )
    assert _match_chinese_edition({"docs": [work, work]}, "Pride and Prejudice", "Jane Austen") is None


@pytest.mark.asyncio
async def test_batch_prefers_catalog_title_over_model(tmp_path, monkeypatch):
    app = create_app(Settings(data_dir=tmp_path, web_search_enabled=True))
    state = app.state.lumina
    repo = BookRepo(state.conn)
    book = repo.insert(
        title="Pride and Prejudice", author="Jane Austen", format="txt", file_path="book.txt"
    )
    url = "https://openlibrary.org/books/OL456M"

    async def lookup(title, author):
        assert (title, author) == ("Pride and Prejudice", "Jane Austen")
        return "傲慢与偏见", url

    async def complete(*args, **kwargs):
        pytest.fail("A verified edition should not trigger AI translation")

    monkeypatch.setattr(book_titles, "_lookup_chinese_edition", lookup)
    monkeypatch.setattr(state.router, "complete", complete)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        assert (await client.post("/books/chinese-titles")).json() == {"queued": 1}
        if task := state.title_translation_tasks.get(book["id"]):
            await asyncio.wait_for(task, 5)
        updated = (await client.get(f"/books/{book['id']}")).json()
        assert updated["chinese_title"] == "傲慢与偏见"
        assert updated["chinese_title_source"] == "catalog"
        assert updated["chinese_title_url"] == url


@pytest.mark.asyncio
async def test_batch_keeps_manual_titles_and_searches_both_names(tmp_path, monkeypatch):
    app = create_app(Settings(data_dir=tmp_path, web_search_enabled=False))
    state = app.state.lumina
    repo = BookRepo(state.conn)
    book = repo.insert(title="Pride and Prejudice", language="en", format="txt", file_path="book.txt")
    native = repo.insert(title="中文书名", language="zh", format="txt", file_path="chinese.txt")
    manually_edited = repo.insert(title="Other Book", format="txt", file_path="custom.txt")
    entered_model = asyncio.Event()
    release_model = asyncio.Event()

    async def complete(*args, **kwargs):
        entered_model.set()
        await release_model.wait()
        return '{"title":"傲慢与偏见"}'

    monkeypatch.setattr(state.router, "complete", complete)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        edited = await client.patch(f"/books/{manually_edited['id']}", json={"title": "我的书"})
        assert edited.json()["original_title"] == "Other Book"
        response = await client.post("/books/chinese-titles")
        assert response.json() == {"queued": 1}
        await asyncio.wait_for(entered_model.wait(), 5)
        task = state.title_translation_tasks[book["id"]]
        assert (await client.post("/books/chinese-titles")).json() == {"queued": 0}

        updated = await client.patch(f"/books/{book['id']}", json={"chinese_title": "傲慢与偏见 · 我的版本"})
        assert updated.json()["chinese_title_source"] == "user"
        release_model.set()
        await asyncio.wait_for(task, 5)

        for title in ("傲慢", "prejudice"):
            hits = (await client.get("/search", params={"q": title})).json()["results"]
            assert [(h["book_id"], h["title"], h["original_title"]) for h in hits] == [
                (book["id"], "傲慢与偏见 · 我的版本", "Pride and Prejudice")
            ]
        assert repo.get(native["id"])["chinese_title"] is None

        cleared = await client.patch(f"/books/{book['id']}", json={"chinese_title": ""})
        assert cleared.json()["chinese_title"] is None
        assert cleared.json()["original_title"] == "Pride and Prejudice"
        assert (await client.post("/books/chinese-titles")).json() == {"queued": 0}
        await client.post(f"/books/{book['id']}/trash")
        assert (await client.get("/search", params={"q": "prejudice"})).json()["results"] == []


@pytest.mark.asyncio
async def test_paste_ingest_queues_ai_title_after_original_is_readable(tmp_path, monkeypatch):
    app = create_app(Settings(data_dir=tmp_path, web_search_enabled=False))
    state = app.state.lumina
    state.job_queue.auto_start_summary = False
    monkeypatch.setattr(routes, "_schedule_classify", lambda *_: None)
    release_model = asyncio.Event()

    async def complete(*args, **kwargs):
        if kwargs.get("profile") == "summarize":
            return '{"category":"文学"}'
        await release_model.wait()
        return '{"title":"示例书名"}'

    monkeypatch.setattr(state.router, "complete", complete)
    async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
        response = await client.post("/books/import-paste", json={
            "text": "Example Book\n\nHere is some English text for the rest of the book."
        })
        book_id = response.json()["book_id"]
        await asyncio.wait_for(state.ingest_tasks[book_id], 10)
        book = (await client.get(f"/books/{book_id}")).json()
        assert book["segment_count"] > 0
        assert book["title"] == book["original_title"] == "Example Book"
        assert book["title_translation_status"] == "pending"
        assert book["chinese_title"] is None

        task = state.title_translation_tasks[book_id]
        release_model.set()
        await asyncio.wait_for(task, 5)
        book = (await client.get(f"/books/{book_id}")).json()
        assert book["chinese_title"] == "示例书名"
        assert book["chinese_title_source"] == "ai"
