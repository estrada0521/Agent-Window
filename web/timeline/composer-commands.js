    let _cmdActiveIdx = -1;
    const messageCopyText = async (contextHash, action) => {
      if (action === "copyNativeLogEntry") {
        const response = await fetch(`/native-log-entry?message=${encodeURIComponent(contextHash)}`);
        if (!response.ok) throw new Error("Native log unavailable");
        return response.text();
      }
      const entry = displayEntriesForData(latestPayloadData).find((entry) => entry.context_hash === contextHash);
      if (!entry) throw new Error("Message unavailable");
      return action === "copyLogEntry" ? JSON.stringify(entry) : messageText(entry);
    };
    let _lastCmdItemsData = [];
    let cancelCmdAutocompleteLoading = () => {};
    const _cmdItems = () => cmdDrop.querySelectorAll(".file-item");
    const showCmdAutocompleteLoading = () => {
      cmdDrop.innerHTML = `<div class="file-dropdown-loading">${loadingIndicatorHtml()}</div>`;
      _cmdActiveIdx = -1;
      if (!cmdDrop.classList.contains("visible")) {
        cmdDrop.style.display = "block";
        cmdDrop.classList.add("visible");
      }
      positionComposerDropdown(cmdDrop);
    };
    const scheduleCmdAutocompleteLoading = (contextKey) => {
      cancelCmdAutocompleteLoading();
      cancelCmdAutocompleteLoading = startDelayedLoading(
        showCmdAutocompleteLoading,
        () => _lastCmdQuery !== contextKey,
      );
    };
    const closeCmdDrop = (event) => {
      const wasVisible = cmdDrop.classList.contains("visible");
      cancelCmdAutocompleteLoading();
      cmdDrop.classList.remove("visible", "is-scrollable");
      cmdDrop.style.display = "none";
      _cmdActiveIdx = -1;
      if (wasVisible && event?.type !== "composer-overlay-close-start") {
        if (isMobileComposer) autoResizeTextarea();
        else positionComposerDropdown(cmdDrop);
      }
    };
    document.addEventListener("composer-overlay-close-start", closeCmdDrop);
    const selectCmd = (idx) => {
      const item = _lastCmdItemsData[idx];
      if (!item) return;
      if (item.insert) {
        const start = item.replaceStart;
        const end = item.replaceEnd;
        if (messageInput.value.slice(start, end).toLowerCase() !== item.query) {
          closeCmdDrop();
          return;
        }
        messageInput.value = messageInput.value.slice(0, start) + item.insert + messageInput.value.slice(end);
        const newPos = start + item.insert.length;
        autoResizeTextarea();
        closeCmdDrop();
        focusMessageInputWithoutScroll(newPos);
        return;
      }
      if (item.has_arg) {
        if (item.id === "terminal" && isMobileComposer) {
          if (pendingAttachments.length || attachUploadsInFlight > 0) {
            closeCmdDrop();
            setError("Remove attachments");
            return;
          }
          messageInput.value = "";
          setTerminalMode(true);
          autoResizeTextarea();
          saveComposerDraft();
          closeCmdDrop();
          focusMessageInputWithoutScroll(0);
          return;
        }
        messageInput.value = item.slash + " ";
        autoResizeTextarea();
        closeCmdDrop();
        focusMessageInputWithoutScroll(messageInput.value.length);
        return;
      }
      messageInput.value = "";
      autoResizeTextarea();
      closeCmdDrop();
      void submitMessage({ closeOverlayOnStart: true, forcedText: item.slash });
    };
    let _lastCmdQuery = "";
    const updateCmdAutocomplete = () => {
      if (isTerminalMode()) {
        closeCmdDrop();
        return;
      }
      const pos = messageInput.selectionEnd;
      const val = messageInput.value;
      const before = val.slice(0, pos);
      const match = before.match(/(^|[^A-Za-z0-9._\/-])(\/[\w-]*)$/);
      if (!match) {
        _lastCmdQuery = "";
        closeCmdDrop();
        return;
      }
      const token = match[2];
      const tokenStart = pos - token.length;
      const atInputStart = tokenStart === 0;
      const query = token.toLowerCase();
      const contextKey = `${pos}:${before}`;
      _lastCmdQuery = contextKey;
      scheduleCmdAutocompleteLoading(contextKey);
      void (async () => {
        let list;
        try {
          list = await loadSlashCommandsOnce();
        } catch (err) {
          cancelCmdAutocompleteLoading();
          closeCmdDrop();
          setError("Commands unavailable", err);
          return;
        }
        cancelCmdAutocompleteLoading();
        if (_lastCmdQuery !== contextKey) return;
        const matches = list.filter((c) => {
          return (atInputStart || c.insert) && (!query || query === "/" || c.slash.toLowerCase().startsWith(query));
        });
        if (!matches.length) {
          closeCmdDrop();
          return;
        }
        _lastCmdItemsData = matches.map((c) => ({
          id: c.id,
          slash: c.slash,
          desc: c.desc,
          has_arg: c.has_arg,
          path: c.path,
          insert: c.insert,
          replaceStart: tokenStart,
          replaceEnd: pos,
          query,
          type: "command",
          label: c.slash,
        }));
        cmdDrop.innerHTML =
          `<div class="file-dropdown-list">` +
          _lastCmdItemsData.map((c, i) =>
            `<div class="file-item" data-idx="${i}">` +
            `<span class="file-item-path"><span class="file-item-name">${escapeHtml(c.label)}</span></span>` +
            `<span class="file-item-size">${escapeHtml(c.desc)}</span>` +
            `</div>`
          ).join("") +
          `</div>`;
        _cmdActiveIdx = -1;
        if (!cmdDrop.classList.contains("visible")) {
          cmdDrop.style.display = "block";
          cmdDrop.classList.add("visible");
        }
        positionComposerDropdown(cmdDrop);
      })();
    };
    messageInput.addEventListener("input", updateCmdAutocomplete);
    messageInput.addEventListener("click", () => setTimeout(updateCmdAutocomplete, 10));
    messageInput.addEventListener("focus", updateCmdAutocomplete);
    cmdDrop.addEventListener("click", (e) => {
      e.stopPropagation();
      const item = e.target.closest(".file-item");
      if (!item) return;
      const idx = parseInt(item.dataset.idx, 10);
      _cmdItems().forEach((node) => node.classList.remove("active"));
      item.classList.add("active");
      _cmdActiveIdx = idx;
      requestAnimationFrame(() => {
        requestAnimationFrame(() => selectCmd(idx));
      });
    });
    cmdDrop.addEventListener("mousedown", (e) => {
      if (e.target.closest(".file-item")) e.preventDefault();
    });
    messageInput.addEventListener("keydown", (e) => {
      if (cmdDrop.style.display === "none" || !cmdDrop.classList.contains("visible")) return;
      const items = _cmdItems();
      if (e.key === "ArrowDown") {
        e.preventDefault();
        items[_cmdActiveIdx]?.classList.remove("active");
        _cmdActiveIdx = Math.min(_cmdActiveIdx + 1, items.length - 1);
        items[_cmdActiveIdx]?.classList.add("active");
        items[_cmdActiveIdx]?.scrollIntoView({ block: "nearest" });
      } else if (e.key === "ArrowUp") {
        e.preventDefault();
        items[_cmdActiveIdx]?.classList.remove("active");
        _cmdActiveIdx = Math.max(_cmdActiveIdx - 1, 0);
        items[_cmdActiveIdx]?.classList.add("active");
        items[_cmdActiveIdx]?.scrollIntoView({ block: "nearest" });
      } else if ((e.key === "Enter" || e.key === "Tab") && _cmdActiveIdx >= 0) {
        e.preventDefault();
        e.stopImmediatePropagation();
        selectCmd(parseInt(items[_cmdActiveIdx].dataset.idx, 10));
      } else if (e.key === "Escape") {
        closeCmdDrop();
      }
    }, true);

    const doCopyFallback = (text) => {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.cssText = "position:fixed;opacity:0;top:0;left:0";
      document.body.appendChild(ta);
      ta.focus(); ta.select();
      const copied = document.execCommand("copy");
      document.body.removeChild(ta);
      return copied ? Promise.resolve() : Promise.reject(new Error("clipboard unavailable"));
    };
    const doCopyText = (text) => {
      if (navigator.clipboard && navigator.clipboard.writeText) {
        return navigator.clipboard.writeText(text).catch(() => doCopyFallback(text));
      }
      return doCopyFallback(text);
    };
    const markCopied = (btn, holdMs = 1500, onEnded) => {
      const copyIcon = btn.dataset.copyIcon || btn.innerHTML;
      const checkIcon = btn.dataset.checkIcon || btn.innerHTML;
      const token = String(Date.now() + Math.random());
      btn.dataset.copyAnimToken = token;
      
      btn.innerHTML = checkIcon;
      btn.classList.add("copied");
      
      setTimeout(() => {
        if (btn.dataset.copyAnimToken !== token) return;
        onEnded?.();
        const restoreIcon = () => {
          if (btn.dataset.copyAnimToken !== token) return;
          btn.classList.remove("copied");
          btn.innerHTML = copyIcon;
        };
        if (onEnded) setTimeout(restoreIcon, 120);
        else restoreIcon();
      }, holdMs);
    };
    let revealMobileCopy = null;
    let hideMobileCopy = null;
    if (document.documentElement.dataset.mobile === "1") {
      let revealedCopyRow = null;
      let revealCopyTimer = 0;
      hideMobileCopy = () => {
        revealedCopyRow?.classList.remove("is-copy-revealed");
        revealedCopyRow = null;
        clearTimeout(revealCopyTimer);
        revealCopyTimer = 0;
      };
      revealMobileCopy = (row) => {
        if (revealedCopyRow && revealedCopyRow !== row) {
          revealedCopyRow.classList.remove("is-copy-revealed");
        }
        revealedCopyRow = row;
        row.classList.add("is-copy-revealed");
        clearTimeout(revealCopyTimer);
        revealCopyTimer = setTimeout(hideMobileCopy, 3000);
      };
    } else {
      let activeHoverCopyBody = null;
      let hoverCopyBody = null;
      let hoverCopyRect = null;
      const clearHoverCopyBody = () => {
        if (activeHoverCopyBody) {
          activeHoverCopyBody.classList.remove("is-hover-copy-hotspot");
        }
        activeHoverCopyBody = null;
        hoverCopyBody = null;
        hoverCopyRect = null;
      };
      messagesEl.addEventListener("pointermove", (e) => {
        const bodyRow = e.target.closest(".message-row .message-body-row");
        if (!bodyRow) {
          clearHoverCopyBody();
          return;
        }
        if (hoverCopyBody !== bodyRow) {
          hoverCopyBody = bodyRow;
          hoverCopyRect = bodyRow.getBoundingClientRect();
        }
        const rect = hoverCopyRect;
        if (!rect?.width) {
          clearHoverCopyBody();
          return;
        }
        const inHotspot = e.clientX >= rect.left + rect.width * (2 / 3);
        if (!inHotspot) {
          if (activeHoverCopyBody === bodyRow) clearHoverCopyBody();
          return;
        }
        if (activeHoverCopyBody === bodyRow) return;
        if (activeHoverCopyBody && activeHoverCopyBody !== bodyRow) {
          activeHoverCopyBody.classList.remove("is-hover-copy-hotspot");
        }
        activeHoverCopyBody = bodyRow;
        bodyRow.classList.add("is-hover-copy-hotspot");
      });
      messagesEl.addEventListener("pointerleave", clearHoverCopyBody);
      messagesEl.addEventListener("scroll", clearHoverCopyBody, { passive: true });
      window.addEventListener("resize", clearHoverCopyBody, { passive: true });
    }
    const openExternalLink = (href) => {
      if (document.documentElement.dataset.nativeApp === "1") {
        window.parent.postMessage({ type: "open-external-url", url: href }, "*");
        return Promise.resolve();
      }
      window.open(href, "_blank", "noopener,noreferrer");
      return Promise.resolve();
    };
    const reportExternalLinkFailure = () => setError("Link failed");
    window.addEventListener("message", (event) => {
      if (event.source !== window.parent || event.data?.type !== "external-url-open-failed") return;
      reportExternalLinkFailure();
    });
    messagesEl.addEventListener("click", (e) => {
      const anyLink = e.target.closest("a[href]");
      if (anyLink) {
        const href = anyLink.getAttribute("href");
        const path = filePathFromLinkAnchor(anyLink);
        if (path) {
          e.preventDefault();
          e.stopPropagation();
          if (anyLink.dataset.directory === "1") {
            void openFolder(path);
            return;
          }
          if (document.documentElement.dataset.mobile !== "1" && e.altKey) {
            void quickLookPaths([path]);
            return;
          }
          if (document.documentElement.dataset.mobile !== "1" && anyLink.dataset.fileLinkOpen === "editor") {
            void openFile(path);
            return;
          }
          void openFileSurface(path, extFromPath(path), anyLink, e);
          return;
        }
        if (href && !href.startsWith("#") && !href.startsWith("javascript:")) {
          e.preventDefault();
          e.stopPropagation();
          void openExternalLink(href).catch(reportExternalLinkFailure);
          return;
        }
      }
      const collapseToggle = e.target.closest(".message-collapse-toggle");
      if (collapseToggle) {
        const row = collapseToggle.closest("article.message-row");
        const contextHash = row?.dataset.contextHash || "";
        if (!row || !contextHash || !isCollapsibleMessageRow(row)) return;
        if (expandedMessageBodies.has(contextHash)) {
          expandedMessageBodies.delete(contextHash);
        } else {
          expandedMessageBodies.add(contextHash);
        }
        syncMessageCollapse(row);
        return;
      }
      const codeCopyBtn = e.target.closest(".code-copy-btn");
      if (codeCopyBtn) {
        const text = blockCopyText(codeCopyBtn);
        doCopyText(text).then(() => {
          markCopied(codeCopyBtn);
        }).catch((err) => setError("Copy failed", err));
        return;
      }
      const btn = e.target.closest(".copy-btn");
      if (btn) {
        e.preventDefault();
        const raw = btn.closest(".message")?.dataset.raw ?? "";
        const row = btn.closest("article.message-row");
        doCopyText(raw).then(() => {
          if (revealMobileCopy && row) {
            revealMobileCopy(row);
            markCopied(btn, 3000, hideMobileCopy);
          } else {
            markCopied(btn, 3000);
          }
        }).catch((err) => setError("Copy failed", err));
        return;
      }
      if (!revealMobileCopy) return;
      const row = e.target.closest("article.message-row");
      if (row) revealMobileCopy(row);
    });
    if (document.documentElement.dataset.mobile !== "1") {
      let selectionBeforeRightClick = null;
      messagesEl.addEventListener("pointerdown", (e) => {
        selectionBeforeRightClick = e.button === 2 ? !!window.getSelection()?.toString() : null;
        if (e.button !== 2) return;
        const messageRow = e.target.closest("article.message-row, .sysmsg-row");
        if (!e.target.closest("a[href]") && !(messageRow && !selectionBeforeRightClick && !e.target.closest("button, input, textarea, select"))) return;
        e.preventDefault();
      }, true);
      messagesEl.addEventListener("mousedown", (e) => {
        if (e.button === 2 && (e.target.closest("a[href]") || (selectionBeforeRightClick === false && e.target.closest("article.message-row, .sysmsg-row") && !e.target.closest("button, input, textarea, select")))) e.preventDefault();
      }, true);
      messagesEl.addEventListener("contextmenu", (e) => {
        const hadSelection = selectionBeforeRightClick ?? !!window.getSelection()?.toString();
        selectionBeforeRightClick = null;
        const anyLink = e.target.closest("a[href]");
        if (!anyLink) {
          const row = e.target.closest("article.message-row, .sysmsg-row");
          if (!row || e.target.closest("button, input, textarea, select")) return;
          if (hadSelection) {
            const selection = window.getSelection();
            const token = selection?.containsNode(e.target, true)
              ? parseInlineCodeFileToken(selection.toString())
              : "";
            if (!token) return;
            e.preventDefault();
            e.stopPropagation();
            void resolveInlineCodeFilePaths([token]).then((resolved) => {
              const path = resolved.get(token) || "";
              if (path) void openFileContextMenu(path, e, { directory: path.endsWith("/") });
            });
            return;
          }
          e.preventDefault();
          e.stopPropagation();
          window.getSelection()?.removeAllRanges();
          if (row.dataset.commitHash) {
            openCommitContextMenu(row.dataset.commitHash, e, row.dataset.contextHash, row.dataset.commitRepo);
            return;
          }
          const entry = displayEntriesForData(latestPayloadData).find((entry) => entry.context_hash === row.dataset.contextHash);
          window.parent.postMessage({ type: "show-message-context-menu", payload: {
            x: e.clientX, y: e.clientY, contextHash: row.dataset.contextHash,
            agent: !!row.dataset.external || (row.dataset.sender !== "user" && row.dataset.sender !== "system"),
            nativeLogAvailable: !!entry?.native_log_path && entry.native_log_offset != null,
          } }, "*");
          return;
        }
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        window.getSelection()?.removeAllRanges();
        if (!anyLink.classList.contains("inline-file-link") && !anyLink.classList.contains("local-file-link")) {
          if (isExternalHref(anyLink.getAttribute("href"))) {
            window.parent.postMessage({
              type: "show-link-context-menu",
              payload: { x: e.clientX, y: e.clientY, url: anyLink.href },
            }, "*");
          }
          return;
        }
        const path = filePathFromLinkAnchor(anyLink);
        if (path) void openFileContextMenu(path, e, { directory: anyLink.dataset.directory === "1" });
      }, true);
      messagesEl.addEventListener("auxclick", (e) => {
        if (e.button !== 1) return;
        const anyLink = e.target.closest("a[href]");
        if (!anyLink) return;
        const href = anyLink.getAttribute("href");
        if (!href || href.startsWith("#") || href.startsWith("javascript:")) return;
        e.preventDefault();
        e.stopPropagation();
        if (filePathFromLinkAnchor(anyLink)) return;
        void openExternalLink(href).catch(reportExternalLinkFailure);
      });
    }
