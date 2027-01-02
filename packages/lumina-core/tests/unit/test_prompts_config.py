"""Prompts configuration load/merge/validation tests."""

from __future__ import annotations

import json
from hashlib import sha256

import pytest

from lumina_core.config import PromptsConfig, load_prompts_config
from lumina_core.prompts_store import (
    _OLD_SUMMARY_DEFAULTS,
    default_prompts,
    load_prompts,
    merge_prompts,
)


def test_load_prompts_config_has_required_placeholders():
    cfg = load_prompts_config()
    cfg.validate_placeholders()
    assert "{style_guidance}" in cfg.segment
    assert cfg.segment_styles is not None
    assert "古文" in cfg.segment_styles


def test_load_prompts_config_matches_defaults_module(tmp_path):
    # An absent YAML file exercises the Python fallback rather than loading YAML twice.
    assert load_prompts_config() == load_prompts_config(tmp_path / "missing.yaml")


def test_load_prompts_upgrades_only_exact_saved_defaults(tmp_path, monkeypatch):
    # Use a small stand-in for the old templates, plus the actual old style.
    old = "你是第三方速读员。请概括 {text}"
    for field in ("segment_cloud", "segment_ollama", "rollup"):
        monkeypatch.setitem(_OLD_SUMMARY_DEFAULTS, field, sha256(old.encode()).hexdigest())
    old_style = (
        "语气：中性第三方速读，清楚可读即可。主要内容侧重：本段新信息与因果。"
        "接着问侧重：基于本段可继续深聊的点。禁止：无依据的文体模仿或煽情。"
    )
    saved = {
        "segment_cloud": old,
        "segment_ollama": None,
        "rollup": old + "。",
        "segment_styles": {"其他": old_style, "文学": "保留意象"},
    }
    path = tmp_path / "config.json"
    path.write_text(json.dumps({"prompts": saved}), encoding="utf-8")
    loaded = load_prompts(tmp_path)
    defaults = default_prompts()
    assert loaded.segment_cloud == defaults.segment_cloud != old
    assert loaded.segment_ollama is None
    assert loaded.rollup == saved["rollup"]
    assert loaded.segment_styles["其他"] == defaults.segment_styles["其他"] != old_style
    assert loaded.segment_styles["文学"] == "保留意象"
    assert json.loads(path.read_text(encoding="utf-8"))["prompts"] == saved


def test_validate_placeholders_rejects_missing_segment_anchor():
    cfg = load_prompts_config()
    cfg.segment = "only {text}"
    with pytest.raises(ValueError, match="segment: missing placeholder"):
        cfg.validate_placeholders()


def test_merge_prompts_clears_optional_overrides():
    base = load_prompts_config()
    existing = base.model_copy(update={"segment_ollama": "custom {text}"})
    incoming = PromptsConfig(
        segment=existing.segment,
        segment_ollama=None,
        segment_cloud=None,
        document=existing.document,
        chat=existing.chat,
        news_chat=existing.news_chat,
        translate=existing.translate,
        classify=existing.classify,
    )
    merged = merge_prompts(incoming, existing)
    assert merged.segment_ollama is None


def test_load_prompts_overlays_config_json(tmp_path):
    data_dir = tmp_path / "data"
    data_dir.mkdir()
    defaults = default_prompts()
    custom_segment = defaults.segment.replace("阅读助手", "自定义助手")
    (data_dir / "config.json").write_text(
        json.dumps({"prompts": {"segment": custom_segment}}, ensure_ascii=False),
        encoding="utf-8",
    )
    loaded = load_prompts(data_dir)
    assert "自定义助手" in loaded.segment
    assert loaded.document == defaults.document
