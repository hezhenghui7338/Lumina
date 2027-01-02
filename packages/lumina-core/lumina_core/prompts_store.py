"""LLM prompt template persistence and merge."""

from __future__ import annotations

from hashlib import sha256
from pathlib import Path
from typing import Any

from lumina_core.config import PromptsConfig, load_prompts_config, normalize_segment_styles

# Settings saved full copies of the bundled templates. Ignore only exact copies
# of the pre-rewrite defaults (config/prompts.yaml at d1e2aae, decoded as UTF-8).
_OLD_SUMMARY_DEFAULTS = {
    "segment": "b332e1e7dd65a2e89f7ac704dc831eb71f292809a44ec21b033bc46d75748eee",
    "segment_ollama": "a0d721026adaf5fb02b5412f3e9905e3909d3d5031fc1d232fdef5d6b2be3623",
    "segment_cloud": "4f64fb4f89ef9fb8ad1c475050cd9611acb410b34b9443f771e6c9a6b2450176",
    "document": "711e92d731fdf1597c585e20a3742ffbe56591676b20a8a0b8c609a48899c375",
    "rollup": "2299b89e5a50639596f70118bc7230beab978e627f472374243709d681f4671b",
    "segment_styles.其他": "ea5d205a19158df0ddc7d6c3584c95fbf3c1f1c1675ec57a03df51737ff93431",
}

_PROMPT_FIELDS = (
    "segment",
    "segment_ollama",
    "segment_cloud",
    "segment_quality",
    "document",
    "chat",
    "news_chat",
    "translate",
    "classify",
    "rollup",
    "document_map",
    "book_intro",
    "segment_styles",
)


def default_prompts() -> PromptsConfig:
    return load_prompts_config()


def _is_old_summary_default(field: str, value: Any) -> bool:
    digest = _OLD_SUMMARY_DEFAULTS.get(field)
    if digest is None or not isinstance(value, str):
        return False
    return sha256(value.encode("utf-8")).hexdigest() == digest


def _overlay_prompts(base: dict[str, Any], raw: dict[str, Any]) -> dict[str, Any]:
    merged = dict(base)
    for field in _PROMPT_FIELDS:
        if field not in raw:
            continue
        value = raw[field]
        if _is_old_summary_default(field, value):
            continue
        if field == "segment_styles":
            if isinstance(value, dict):
                styles = {
                    key: style
                    for key, style in value.items()
                    if not _is_old_summary_default(f"segment_styles.{key}", style)
                }
                merged[field] = normalize_segment_styles({**(merged[field] or {}), **styles})
            continue
        if field in ("segment_ollama", "segment_cloud", "segment_quality"):
            if value is None or (isinstance(value, str) and not value.strip()):
                merged[field] = None
            else:
                merged[field] = value
        elif field in ("rollup", "document_map", "book_intro"):
            if isinstance(value, str) and value.strip():
                merged[field] = value
        elif isinstance(value, str) and value.strip():
            merged[field] = value
    return merged


def load_prompts(data_dir: Path) -> PromptsConfig:
    """Load bundled defaults, overlay config.json prompts field."""
    base = default_prompts().model_dump()
    path = data_dir / "config.json"
    if path.exists():
        import json

        raw = json.loads(path.read_text(encoding="utf-8")) or {}
        prompts_raw = raw.get("prompts")
        if isinstance(prompts_raw, dict):
            base = _overlay_prompts(base, prompts_raw)
    return PromptsConfig.model_validate(base)


def merge_prompts(incoming: PromptsConfig, existing: PromptsConfig) -> PromptsConfig:
    """Merge PUT body with existing prompts; null/empty optional overrides clear."""
    data = existing.model_dump()
    incoming_data = incoming.model_dump()
    for field in _PROMPT_FIELDS:
        if field not in incoming_data:
            continue
        value = incoming_data[field]
        if field == "segment_styles":
            if isinstance(value, dict):
                data[field] = normalize_segment_styles(
                    {**(data.get("segment_styles") or {}), **value}
                )
            continue
        if field in ("segment_ollama", "segment_cloud", "segment_quality"):
            if value is None or (isinstance(value, str) and not value.strip()):
                data[field] = None
            else:
                data[field] = value
        elif field in ("rollup", "document_map", "book_intro"):
            if isinstance(value, str) and value.strip():
                data[field] = value
        elif isinstance(value, str) and value.strip():
            data[field] = value
    merged = PromptsConfig.model_validate(data)
    merged.validate_placeholders()
    return merged


def prompts_to_dict(prompts: PromptsConfig) -> dict[str, Any]:
    data = prompts.model_dump()
    data["segment_styles"] = normalize_segment_styles(data.get("segment_styles"))
    return data
