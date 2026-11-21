"""Render local Markdown and resolve its preview images within the workspace."""

from base64 import b64encode
from pathlib import Path
import re
from urllib.parse import unquote, urlsplit

import markdown
from markdown.treeprocessors import Treeprocessor


FRONTMATTER = re.compile(r"\A---[ \t]*\n.*?^---[ \t]*(?:\n|$)", re.MULTILINE | re.DOTALL)
BLOCK_COMMENT = re.compile(r"^<!--[^\n]*-->[ \t]*$", re.MULTILINE)
IMAGE_TYPES = {
    ".gif": "image/gif", ".jpg": "image/jpeg", ".jpeg": "image/jpeg",
    ".png": "image/png", ".svg": "image/svg+xml", ".webp": "image/webp",
}


class PreviewAssets(Treeprocessor):
    def __init__(self, renderer, note: Path, workspace: Path):
        super().__init__(renderer)
        self.directory = note.parent
        self.workspace = workspace.resolve()
        self.images: dict[Path, str] = {}

    def local_path(self, url) -> Path | None:
        if url.scheme or url.netloc or not url.path:
            return None
        path = (self.directory / unquote(url.path)).resolve()
        return path if path.is_relative_to(self.workspace) and path.is_file() else None

    def run(self, root):
        for image in root.iter("img"):
            source = image.attrib.pop("src", "")
            try:
                path = self.local_path(urlsplit(source))
                mime = IMAGE_TYPES.get(path.suffix.lower()) if path else None
                if path and mime:
                    if path not in self.images:
                        content = b64encode(path.read_bytes()).decode("ascii")
                        self.images[path] = f"data:{mime};base64,{content}"
                    image.set("src", self.images[path])
            except (OSError, ValueError, RuntimeError):
                continue

        for link in root.iter("a"):
            href = link.attrib.pop("href", "")
            try:
                url = urlsplit(href)
                if url.scheme in {"http", "https", "mailto"} or href.startswith("#"):
                    link.set("href", href)
                elif path := self.local_path(url):
                    fragment = f"#{url.fragment}" if url.fragment else ""
                    link.set("href", path.as_uri() + fragment)
            except (OSError, ValueError, RuntimeError):
                continue
        return root


def render_markdown_preview(text: str, note: Path, workspace: Path) -> str:
    """Render the note body with scoped local images and without raw HTML."""
    renderer = markdown.Markdown(extensions=["tables", "fenced_code", "sane_lists", "toc", "pymdownx.tilde"])
    renderer.preprocessors.deregister("html_block")
    renderer.inlinePatterns.deregister("html")
    renderer.treeprocessors.register(PreviewAssets(renderer, note, workspace), "preview_assets", 4)
    body = FRONTMATTER.sub("", text.replace("\r\n", "\n"), count=1)
    return renderer.convert(BLOCK_COMMENT.sub("", body))
