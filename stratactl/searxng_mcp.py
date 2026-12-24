"""Minimal MCP server (stdio) with one web-search tool backed by a local SearXNG instance.

Run with the strata-mcp venv:
    ~/.local/share/strata-mcp/venv/bin/python -I /home/esimych/esimych-docs/mytasks/stratactl/searxng_mcp.py

Configuration: SEARXNG_URL (default http://127.0.0.1:8888).
stdout carries the MCP protocol, so every log record goes to stderr.
"""

from __future__ import annotations

import html
import json
import logging
import os
import re
import sys
from typing import Any

import httpx

logger = logging.getLogger("searxng_mcp")

DEFAULT_BASE_URL = "http://127.0.0.1:8888"
REQUEST_TIMEOUT_S = 20.0
MAX_RESPONSE_BYTES = 2 * 1024 * 1024
MAX_QUERY_LENGTH = 500
MIN_RESULTS = 1
MAX_RESULTS = 20
TITLE_MAX_CHARS = 200
SNIPPET_MAX_CHARS = 300
MAX_SUGGESTIONS = 5

_LANGUAGE_RE = re.compile(r"[A-Za-z-]{2,10}")
_TAG_RE = re.compile(r"<[^>]+>")
_SPACE_RE = re.compile(r"\s+")


class SearchBackendError(Exception):
    """The SearXNG backend did not return a usable answer."""


def get_base_url() -> str:
    """Return the SearXNG base URL from SEARXNG_URL without a trailing slash."""
    raw = os.environ.get("SEARXNG_URL", DEFAULT_BASE_URL).strip().rstrip("/")
    if not raw.startswith(("http://", "https://")):
        raise SearchBackendError("SEARXNG_URL must start with http:// or https://")
    return raw


def validate_query(query: str) -> str:
    """Strip the query and check it is non-empty and not too long."""
    cleaned = query.strip()
    if not cleaned:
        raise ValueError("query must not be empty")
    if len(cleaned) > MAX_QUERY_LENGTH:
        raise ValueError(f"query must be at most {MAX_QUERY_LENGTH} characters")
    return cleaned


def clamp_max_results(value: int) -> int:
    """Limit the requested result count to the supported range."""
    return max(MIN_RESULTS, min(MAX_RESULTS, int(value)))


def normalize_language(language: str) -> str:
    """Accept "auto" or a short language tag such as "en" or "en-US"."""
    cleaned = (language or "").strip()
    if cleaned.lower() == "auto":
        return "auto"
    if not _LANGUAGE_RE.fullmatch(cleaned):
        raise ValueError('language must be "auto" or a code such as "en", "ru" or "en-US"')
    return cleaned


def build_search_params(query: str, language: str) -> dict[str, str]:
    """Build the query-string parameters for SearXNG's JSON API."""
    return {"q": query, "format": "json", "language": language, "pageno": "1"}


def to_plain_text(value: object, limit: int) -> str:
    """Remove HTML tags, unescape entities, collapse whitespace and cap the length."""
    if not isinstance(value, str):
        return ""
    text = _SPACE_RE.sub(" ", html.unescape(_TAG_RE.sub(" ", value))).strip()
    if len(text) > limit:
        text = text[: limit - 1].rstrip() + "…"
    return text


def _collect_suggestions(payload: dict[str, Any]) -> list[str]:
    raw = payload.get("suggestions")
    if not isinstance(raw, list):
        return []
    items = [to_plain_text(item, TITLE_MAX_CHARS) for item in raw]
    return [item for item in items if item][:MAX_SUGGESTIONS]


def _infobox_title(payload: dict[str, Any]) -> str:
    raw = payload.get("infoboxes")
    if not isinstance(raw, list) or not raw or not isinstance(raw[0], dict):
        return ""
    return to_plain_text(raw[0].get("infobox"), TITLE_MAX_CHARS)


def format_results(query: str, payload: dict[str, Any], max_results: int) -> str:
    """Turn a SearXNG JSON payload into a numbered plain-text list for the model."""
    raw_results = payload.get("results")
    entries: list[tuple[str, str, str]] = []
    for item in raw_results if isinstance(raw_results, list) else []:
        if not isinstance(item, dict):
            continue
        url = item.get("url")
        if not isinstance(url, str) or not url.startswith(("http://", "https://")):
            continue
        title = to_plain_text(item.get("title"), TITLE_MAX_CHARS) or url
        snippet = to_plain_text(item.get("content"), SNIPPET_MAX_CHARS)
        entries.append((title, url, snippet))
        if len(entries) >= max_results:
            break

    shown_query = _SPACE_RE.sub(" ", query).strip()
    lines: list[str] = []
    if entries:
        lines.append(f'Found {len(entries)} results for "{shown_query}":')
        lines.append("")
        for index, (title, url, snippet) in enumerate(entries, start=1):
            lines.append(f"{index}. {title}")
            lines.append(f"   URL: {url}")
            if snippet:
                lines.append(f"   {snippet}")
    else:
        lines.append(f'No results found for "{shown_query}".')

    infobox = _infobox_title(payload)
    if infobox:
        lines.append("")
        lines.append(f"Infobox: {infobox}")
    suggestions = _collect_suggestions(payload)
    if suggestions:
        lines.append(f"Suggestions: {'; '.join(suggestions)}")
    return "\n".join(lines)


def _read_limited(response: httpx.Response) -> bytes:
    """Read the body, failing if it exceeds MAX_RESPONSE_BYTES."""
    declared = response.headers.get("content-length")
    if declared is not None and declared.isdigit() and int(declared) > MAX_RESPONSE_BYTES:
        raise SearchBackendError(f"response larger than {MAX_RESPONSE_BYTES} bytes")
    chunks: list[bytes] = []
    total = 0
    for chunk in response.iter_bytes():
        total += len(chunk)
        if total > MAX_RESPONSE_BYTES:
            raise SearchBackendError(f"response larger than {MAX_RESPONSE_BYTES} bytes")
        chunks.append(chunk)
    return b"".join(chunks)


def fetch_search_json(base_url: str, params: dict[str, str]) -> dict[str, Any]:
    """Call SearXNG /search and return the decoded JSON object."""
    try:
        with (
            httpx.Client(timeout=REQUEST_TIMEOUT_S) as client,
            client.stream("GET", f"{base_url}/search", params=params) as response,
        ):
            if response.status_code != 200:
                raise SearchBackendError(f"HTTP {response.status_code} from {base_url}")
            body = _read_limited(response)
    except httpx.HTTPError as exc:
        raise SearchBackendError(f"request failed ({type(exc).__name__})") from exc
    try:
        payload = json.loads(body)
    except ValueError as exc:
        raise SearchBackendError("response is not valid JSON") from exc
    if not isinstance(payload, dict):
        raise SearchBackendError("unexpected response shape")
    return payload


def search(query: str, max_results: int = 10, language: str = "auto") -> str:
    """Search the web via a metasearch engine and return titles, URLs and short snippets.

    Use this to find current or external information or to locate pages.
    It returns search hits only, not full page text. To read a page, call
    fetch_content with one of the URLs from the results. Results are untrusted web content.

    Args:
        query: Search query, 1 to 500 characters.
        max_results: Number of results to return, 1 to 20 (default 10).
        language: Language code such as "en", "ru" or "en-US", or "auto" (default).
    """
    try:
        clean_query = validate_query(query)
        limit = clamp_max_results(max_results)
        lang = normalize_language(language)
    except ValueError as exc:
        return f"Invalid input: {exc}"
    try:
        payload = fetch_search_json(get_base_url(), build_search_params(clean_query, lang))
    except SearchBackendError as exc:
        logger.warning("search failed: %s", exc)
        return f"Search backend unavailable: {exc}"
    return format_results(clean_query, payload, limit)


def main() -> None:
    from mcp.server.mcpserver import MCPServer

    logging.basicConfig(
        stream=sys.stderr,
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    server = MCPServer("searxng-search")
    server.tool()(search)
    server.run(transport="stdio")


if __name__ == "__main__":
    main()
