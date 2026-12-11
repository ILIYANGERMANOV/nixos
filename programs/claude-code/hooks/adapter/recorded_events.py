"""What the adapter tests share: the hook payloads one real live probe run
(contract/live.py) recorded, as Claude Code sent them, and the transcripts
they name."""

import json
from pathlib import Path
from typing import cast

from agent_hook import JsonObject

_RECORDED = cast(
    "JsonObject",
    json.loads(
        (
            Path(__file__).parents[1] / "contract" / "fixtures" / "live-run.json"
        ).read_text()
    ),
)
_LIVE_RUN = cast("list[JsonObject]", _RECORDED["events"])


def recorded_all(event: str) -> list[JsonObject]:
    """Every `event` (a `hook_event_name`) the live probe recorded."""
    return [e for e in _LIVE_RUN if e["hook_event_name"] == event]


def recorded(event: str) -> JsonObject:
    """The first `event` the live probe recorded."""
    return recorded_all(event)[0]


def recorded_transcripts() -> dict[str, str]:
    """The live probe's transcripts by path, cut to the lines it checks."""
    return cast("dict[str, str]", _RECORDED["transcripts"])
