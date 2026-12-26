    const normalizeEscapedLineBreaks = (value) => {
      if (!/\\[rn]/.test(value)) return value;
      const matches = value.match(/\\r\\n|\\n|\\r/g);
      if (matches.length < 2 && !/\\n\\n|\\n\s*(?:[-*]|\d+\.|#{1,6}\s)/.test(value)) return value;
      return value.replace(/\\r\\n|\\n|\\r/g, "\n");
    };
    const applyWrittenOrderedListNumbers = (root, source) => {
      const values = [];
      const walk = (tokens) => {
        for (const token of tokens) {
          if (token.type === "list" && token.ordered) {
            for (const item of token.items) {
              const match = item.raw.match(/^\s*(\d{1,9})[.)]/);
              values.push(match ? match[1] : "");
              walk(item.tokens);
            }
          } else if (token.tokens) {
            walk(token.tokens);
          }
        }
      };
      walk(marked.lexer(source, { breaks: true, gfm: true }));
      const items = root.querySelectorAll("ol > li");
      if (!values.length || values.length !== items.length) return;
      items.forEach((item, index) => {
        if (values[index]) item.setAttribute("value", values[index]);
      });
    };
    const markMarkdownLocalFileCandidates = (root) => {
      root.querySelectorAll("a[href]").forEach((anchor) => {
        if (anchor.classList.contains("inline-file-link")) return;
        const href = anchor.getAttribute("href").trim();
        if (!pathFromLocalHref(href)) return;
        anchor.classList.add("local-file-candidate");
        anchor.dataset.localFileHref = href;
        anchor.removeAttribute("href");
      });
    };
    let markdownLibrariesSettled = document.readyState === "complete";
    if (!markdownLibrariesSettled) {
      window.addEventListener("DOMContentLoaded", () => {
        markdownLibrariesSettled = true;
        rerenderCurrentMessages({ suppressEntryAnimation: true });
      }, { once: true });
    }
    const renderMarkdown = (text, { images = false } = {}) => {
      const librariesPending = !markdownLibrariesSettled
        && (typeof marked === "undefined" || typeof DOMPurify === "undefined");
      let error = typeof marked === "undefined" ? "Failed to load marked CDN"
        : typeof DOMPurify === "undefined" ? "Failed to load DOMPurify CDN"
        : !DOMPurify.isSupported ? "DOMPurify is unsupported in this browser" : "";
      if (!error) {
        try {
          return renderMarkdownContent(text, images);
        } catch (err) {
          console.error("markdown render failed", err);
          error = `Markdown rendering failed: ${err.message}`;
        }
      }
      return `<div class="markdown-plain-text" data-markdown-error="${escapeHtml(librariesPending ? "" : error).replaceAll('"', '&quot;')}">${escapeHtml(text)}</div>`;
    };
    const renderMarkdownContent = (text, images) => {
      let frontmatterHtml = "";
      let bodyText = text;
      const frontmatter = extractFrontmatter(text);
      if (frontmatter) {
        const parsed = parseSimpleFrontmatter(frontmatter.yamlText);
        if (Object.keys(parsed).length) {
          frontmatterHtml = frontmatterTableHtml(parsed);
          bodyText = frontmatter.body;
        }
      }
      text = bodyText;
      const mathBlocks = [];
      let placeholderCount = 0;

      const codeBlocks = [];
      let codeCount = 0;
      let processedText = text.replace(/(```[\s\S]*?```|`[^`\n]+`)/g, (match) => {
        const id = `code-placeholder-${codeCount++}`;
        codeBlocks.push({ id, content: match });
        return `\x00CODE:${id}\x00`;
      });

      processedText = processedText.replace(/(\\\[[\s\S]+?\\\]|\\\([\s\S]+?\\\)|\$\$[\s\S]+?\$\$|\$(?![\s$])[^$\n]*?(?<!\s)\$(?![\d$]))/g, (match) => {
        const id = `math-placeholder-${placeholderCount++}`;
        mathBlocks.push({ id, content: match });
        return `<span class="MATH_SAFE_BLOCK" data-id="${id}"></span>`;
      });

      processedText = normalizeEscapedLineBreaks(processedText);
      processedText = processedText.replace(/:codex-file-citation\{[^}\n]*\bpath="([^"\n]+)"[^}\n]*\}/g, (_, path) => {
        const label = path.split("/").pop() || path;
        return `<a href="${escapeHtml(path).replaceAll('"', '&quot;')}">${escapeHtml(label)}</a>`;
      });

      processedText = processedText.replace(/\x00CODE:(code-placeholder-\d+)\x00/g, (_, id) => {
        const block = codeBlocks.find((b) => b.id === id);
        return block ? block.content : "";
      });

      const renderer = new marked.Renderer();
      renderer.table = function (token) {
        let raw = token.raw;
        for (const block of mathBlocks) {
          raw = raw.replaceAll(`<span class="MATH_SAFE_BLOCK" data-id="${block.id}"></span>`, block.content);
        }
        return marked.Renderer.prototype.table.call(this, token)
          .replace("<table>", `<table data-copy-text="${escapeHtml(raw).replaceAll('"', "&quot;")}">`);
      };
      let html = marked.parse(processedText, { breaks: true, gfm: true, renderer });
      if (typeof rewriteMarkdownHtml === "function") {
        html = rewriteMarkdownHtml(html);
      }

      const tempDiv = DOMPurify.sanitize(html, {
        USE_PROFILES: { html: true, svg: true, svgFilters: true, mathMl: true },
        FORBID_TAGS: ["style", "iframe", "object", "embed", "form"],
        FORBID_ATTR: ["style"],
        ADD_ATTR: ["target"],
        ALLOWED_URI_REGEXP: /^(?!javascript:)/i,
        CUSTOM_ELEMENT_HANDLING: { tagNameCheck: /./, attributeNameCheck: /./, allowCustomizedBuiltInElements: true },
        RETURN_DOM: true,
      });
      if (!images) tempDiv.querySelectorAll("img[src]").forEach((image) => {
        const link = document.createElement("a");
        link.setAttribute("href", image.getAttribute("src"));
        link.textContent = image.alt || image.getAttribute("src");
        image.replaceWith(link);
      });
      applyWrittenOrderedListNumbers(tempDiv, processedText);
      tempDiv.querySelectorAll(".MATH_SAFE_BLOCK").forEach((span) => {
        const block = mathBlocks.find((b) => b.id === span.dataset.id);
        if (block) {
          const content = block.content.startsWith("$") && !block.content.startsWith("$$")
            ? `\\(${block.content.slice(1, -1)}\\)`
            : block.content;
          span.replaceWith(document.createTextNode(content));
        }
      });
      if (mathBlocks.length) {
        const marker = document.createElement("span");
        marker.className = "math-render-needed";
        marker.hidden = true;
        tempDiv.prepend(marker);
      }
      const copySvg = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><rect x="9" y="9" width="13" height="13" rx="2" ry="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/></svg>';
      const checkSvg = '<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><polyline points="20 6 9 17 4 12"/></svg>';
      const copyButtonHtml = `<button class="code-copy-btn" type="button" title="Copy" aria-label="Copy" data-copy-icon="${escapeHtml(copySvg).replaceAll('"', "&quot;")}" data-check-icon="${escapeHtml(checkSvg).replaceAll('"', "&quot;")}">${copySvg}</button>`;
      tempDiv.querySelectorAll("pre, table").forEach((block) => {
        const wrap = document.createElement("div");
        wrap.className = block.matches("table") ? "table-copy-wrap" : "code-block-wrap";
        block.parentNode.insertBefore(wrap, block);
        wrap.appendChild(block);
        wrap.insertAdjacentHTML("beforeend", copyButtonHtml);
      });
      tempDiv.querySelectorAll("blockquote").forEach((quote) => {
        if (!quote.parentElement?.closest("blockquote")) quote.insertAdjacentHTML("beforeend", copyButtonHtml);
      });

      if (frontmatterHtml) tempDiv.insertAdjacentHTML("afterbegin", frontmatterHtml);
      markMarkdownLocalFileCandidates(tempDiv);

      const out = tempDiv.innerHTML;
      return typeof injectFileCards === "function" ? injectFileCards(out) : out;
    };
    const blockCopyText = (button) => {
      const wrap = button.closest(".code-block-wrap, .table-copy-wrap, blockquote");
      if (wrap.matches(".table-copy-wrap")) {
        const table = wrap.querySelector("table");
        if (table.hasAttribute("data-copy-text")) return table.dataset.copyText;
        return table.outerHTML;
      }
      return wrap.matches("blockquote") ? wrap.innerText.trimEnd() : (wrap.querySelector("code") || wrap.querySelector("pre")).textContent;
    };
