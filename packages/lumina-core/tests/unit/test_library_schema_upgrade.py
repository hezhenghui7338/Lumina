"""Regression: legacy SQLite schema upgrades must not break library/reader APIs."""

from __future__ import annotations

import sqlite3
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

from lumina_core.config import Settings
from lumina_core.db.repos import BookRepo
from lumina_core.db.schema import init_db
from lumina_core.main import create_app
from lumina_core.models.router import set_router
from tests.support.mock_router import MockModelRouter

BOOK_ID = "b1"
SEG_ID = "s1"

REQUIRED_BOOK_COLUMNS = frozenset(
    {
        "is_favorite",
        "trashed_at",
        "rating",
        "category",
        "last_opened_at",
        "index_status",
        "summarize_intent",
        "current_segment_index",
        "cover_path",
        "language",
        "target_language",
        "translation_mode",
        "summary_ready_count",
        "summary_total_count",
    }
)
REQUIRED_SEGMENT_COLUMNS = frozenset(
    {
        "chapter",
        "page_range",
        "summary_json",
        "label",
        "translation",
        "char_count",
        "summary_provider",
        "summary_model",
        "summary_duration_s",
        "summary_llm_attempts",
        "summary_tier",
    }
)


def _create_legacy_db(db_path: Path) -> None:
    """Simulate a pre-library-upgrade Lumina database."""
    conn = sqlite3.connect(db_path)
    conn.executescript(
        """
        CREATE TABLE books (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          author TEXT,
          format TEXT NOT NULL,
          file_path TEXT NOT NULL,
          segment_count INTEGER DEFAULT 0,
          status TEXT DEFAULT 'unread',
          file_hash TEXT,
          metadata_json TEXT,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );
        CREATE TABLE segments (
          id TEXT PRIMARY KEY,
          book_id TEXT NOT NULL,
          idx INTEGER NOT NULL,
          label TEXT,
          anchor_label TEXT,
          raw_text TEXT,
          summary_status TEXT DEFAULT 'pending',
          retry_count INTEGER DEFAULT 0
        );
        CREATE TABLE notes (
          id TEXT PRIMARY KEY,
          book_id TEXT NOT NULL,
          segment_id TEXT,
          content TEXT NOT NULL,
          type TEXT NOT NULL,
          created_at TEXT NOT NULL
        );
        CREATE TABLE jobs (
          id TEXT PRIMARY KEY,
          book_id TEXT,
          kind TEXT,
          status TEXT,
          created_at TEXT,
          updated_at TEXT
        );
        CREATE TABLE chat_sessions (
          id TEXT PRIMARY KEY,
          book_id TEXT,
          scope TEXT,
          updated_at TEXT
        );
        CREATE TABLE chat_messages (
          id TEXT PRIMARY KEY,
          session_id TEXT,
          role TEXT,
          content TEXT,
          created_at TEXT
        );
        CREATE VIRTUAL TABLE search_fts USING fts5(
          book_id UNINDEXED,
          segment_id UNINDEXED,
          note_id UNINDEXED,
          kind UNINDEXED,
          title,
          body,
          tokenize='trigram'
        );
        INSERT INTO books VALUES (
          'b1', 'Legacy Book', NULL, 'txt', '/tmp/legacy.txt',
          1, 'reading', 'hash1', '{}',
          '2024-01-01T00:00:00+00:00', '2024-01-01T00:00:00+00:00'
        );
        INSERT INTO segments VALUES (
          's1', 'b1', 0, '开篇', '段 1', 'hello world', 'ready', 0
        );
        """
    )
    conn.commit()
    conn.close()


@pytest.fixture
def legacy_upgraded_client(tmp_path, monkeypatch):
    monkeypatch.setenv("LUMINA_DATA_DIR", str(tmp_path))
    db_path = tmp_path / "lumina.db"
    _create_legacy_db(db_path)

    # Prove legacy schema breaks list queries before migration.
    raw = sqlite3.connect(db_path)
    raw.row_factory = sqlite3.Row
    with pytest.raises(sqlite3.OperationalError, match="trashed_at|last_opened_at"):
        BookRepo(raw).list_books(sort="recent")
    raw.close()

    init_db(db_path)

    router = MockModelRouter(responses={"summarize": {"category": "文学"}})
    app = create_app(Settings(data_dir=tmp_path))
    app.state.lumina.router = router
    app.state.lumina.job_queue.router = router
    set_router(router)
    with TestClient(app) as client:
        yield client


def test_legacy_schema_migrates_required_columns(tmp_path):
    db_path = tmp_path / "legacy.db"
    _create_legacy_db(db_path)
    conn = init_db(db_path)

    book_cols = {row[1] for row in conn.execute("PRAGMA table_info(books)")}
    seg_cols = {row[1] for row in conn.execute("PRAGMA table_info(segments)")}
    note_cols = {row[1] for row in conn.execute("PRAGMA table_info(notes)")}

    assert REQUIRED_BOOK_COLUMNS <= book_cols
    assert REQUIRED_SEGMENT_COLUMNS <= seg_cols
    assert "quote" in note_cols
    node_cols = {row[1] for row in conn.execute("PRAGMA table_info(summary_nodes)")}
    assert {"book_id", "level", "summary_json"} <= node_cols
    conn.close()


def test_legacy_title_migration_preserves_custom_names(tmp_path):
    db_path = tmp_path / "legacy.db"
    _create_legacy_db(db_path)
    with sqlite3.connect(db_path) as raw:
        raw.execute(
            "UPDATE books SET title = ?, metadata_json = ? WHERE id = ?",
            ("我的书名", '{"title_user_set":true,"title":"Imported Book"}', BOOK_ID),
        )
        for book_id, metadata in [("unknown", '{"title_user_set":true}'), ("ordinary", "broken JSON")]:
            raw.execute(
                """INSERT INTO books (id, title, format, file_path, metadata_json, created_at, updated_at)
                   VALUES (?, 'Existing Title', 'txt', '/tmp/book.txt', ?, '', '')""",
                (book_id, metadata),
            )

    conn = init_db(db_path)
    repo = BookRepo(conn)
    book = repo.get(BOOK_ID)
    assert book["title"] == "我的书名"
    assert book["original_title"] == "Imported Book"
    assert book["chinese_title"] is None
    assert repo.get("unknown")["original_title"] is None
    assert repo.get("ordinary")["original_title"] == "Existing Title"
    conn.close()


def test_legacy_db_library_apis_return_200(legacy_upgraded_client):
    client = legacy_upgraded_client

    assert client.get("/books", params={"sort": "recent"}).status_code == 200
    assert client.get("/books", params={"sort": "favorite"}).status_code == 200
    assert client.get("/books", params={"sort": "progress"}).status_code == 200

    book = client.get(f"/books/{BOOK_ID}")
    assert book.status_code == 200
    assert book.json()["title"] == "Legacy Book"

    segments = client.get(f"/books/{BOOK_ID}/segments")
    assert segments.status_code == 200
    body = segments.json()["segments"]
    assert len(body) == 1
    assert body[0]["idx"] == 0
    assert "raw_text" not in body[0]
    assert "char_count" in body[0]

    opened = client.post(f"/books/{BOOK_ID}/open")
    assert opened.status_code == 200
    assert opened.json()["status"] == "opened"


def test_legacy_db_list_books_after_migration(tmp_path):
    db_path = tmp_path / "legacy.db"
    _create_legacy_db(db_path)
    conn = init_db(db_path)
    repo = BookRepo(conn)

    recent = repo.list_books(sort="recent")
    assert len(recent) == 1
    assert recent[0]["id"] == BOOK_ID

    favorites = repo.list_books(sort="favorite")
    assert len(favorites) == 1

    by_progress = repo.list_books(sort="progress")
    assert len(by_progress) == 1
    assert by_progress[0]["id"] == BOOK_ID
    conn.close()


def test_legacy_schema_migrates_all_fresh_book_columns(tmp_path):
    """Migrated legacy DBs must have the same books columns as a newly created DB.

    sort=progress and reading filters reference current_segment_index; if that
    column is in SCHEMA_SQL but missing from _BOOK_COLUMNS, GET /books returns 503.
    """
    legacy_path = tmp_path / "legacy.db"
    _create_legacy_db(legacy_path)
    legacy = init_db(legacy_path)
    migrated = {row[1] for row in legacy.execute("PRAGMA table_info(books)")}
    legacy.close()

    fresh = init_db(tmp_path / "fresh.db")
    expected = {row[1] for row in fresh.execute("PRAGMA table_info(books)")}
    fresh.close()

    assert expected <= migrated, f"legacy upgrade missing books columns: {expected - migrated}"


def test_migrate_segments_skips_summary_tier_update_when_column_exists(tmp_path):
    """Cold start must not full-scan segments for summary_tier every launch.

    A multi-GB library with ~180k raw_text rows takes 10–20s for that UPDATE
    even when 0 rows match. Only backfill when the column was just added.
    """
    from lumina_core.db import schema

    db_path = tmp_path / "tier.db"
    conn = init_db(db_path)
    # Bulky rows so a mistaken full-table UPDATE would be noticeable in CI.
    blob = "汉" * 50_000
    for i in range(40):
        conn.execute(
            "INSERT INTO segments (id, book_id, idx, raw_text, summary_status, summary_tier) "
            "VALUES (?, 'b-skip', ?, ?, 'pending', 'normal')",
            (f"s{i}", i, blob),
        )
    conn.commit()
    baseline = conn.total_changes
    schema._migrate_segments(conn)
    assert conn.total_changes == baseline, "must not UPDATE segments when summary_tier exists"
    conn.close()


def test_migrate_segments_backfills_tier_only_when_column_added(tmp_path):
    """Adding summary_tier for the first time still backfills NULLs once."""
    from lumina_core.db import schema

    db_path = tmp_path / "pre_tier.db"
    conn = sqlite3.connect(db_path)
    conn.executescript(
        """
        CREATE TABLE books (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL,
          format TEXT NOT NULL,
          file_path TEXT NOT NULL,
          created_at TEXT NOT NULL,
          updated_at TEXT NOT NULL
        );
        CREATE TABLE segments (
          id TEXT PRIMARY KEY,
          book_id TEXT NOT NULL,
          idx INTEGER NOT NULL,
          raw_text TEXT,
          summary_status TEXT DEFAULT 'pending'
        );
        INSERT INTO books VALUES ('b1', 'T', 'txt', '/t', 't', 't');
        INSERT INTO segments VALUES ('s1', 'b1', 0, 'hello', 'pending');
        """
    )
    conn.commit()
    conn.close()

    conn = init_db(db_path)
    row = conn.execute(
        "SELECT summary_tier FROM segments WHERE id = 's1'"
    ).fetchone()
    assert row is not None
    assert row[0] == "normal"
    conn.close()
