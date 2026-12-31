    let _deskAlwaysOnTop = false;
    function applyDeskAlwaysOnTop(on) {
      _deskAlwaysOnTop = !!on;
      if (_deskAlwaysOnTop) document.documentElement.dataset.alwaysOnTop = "1";
      else delete document.documentElement.dataset.alwaysOnTop;
      const invoke = getNativeInvoke();
      if (typeof invoke === "function") {
        invoke("set_always_on_top", { on: _deskAlwaysOnTop }).catch((err) => {
          setError("Always on top failed", err);
        });
      }
    }
    function toggleDeskAlwaysOnTop() {
      applyDeskAlwaysOnTop(!_deskAlwaysOnTop);
    }

    const DESK_DEFAULT_WINDOW_HEIGHT = 896;
    let _deskAutoWindowHeight = false;
    let _deskLastFitTarget = 0;
    let _deskFitWidthSnapPending = false;
    let _deskFitCollapsed = false;
    let _deskFitMessageCount = 1;
    const DESK_COLLAPSED_FIT_HEIGHT = 48;
    function setDeskFitCollapsed(on) {
      const next = !!on;
      if (next === _deskFitCollapsed) return;
      _deskFitCollapsed = next;
      _deskLastFitTarget = 0;
      if (next) document.documentElement.dataset.fitCollapsed = "1";
      else delete document.documentElement.dataset.fitCollapsed;
      _deskTimelineFrame?.contentWindow?.postMessage({ type: "hub-fit-collapsed", on: next }, "*");
      if (next) {
        const invoke = getNativeInvoke();
        if (typeof invoke === "function") {
          invoke("set_window_height", {
            height: Math.round(DESK_COLLAPSED_FIT_HEIGHT * currentDeskTextSizePx() / DESK_TEXT_SIZE_DEFAULT),
          }).catch((err) => setError("Window height failed", err));
        }
        _deskTimelineFrame?.contentWindow?.focus();
      }
    }
    function toggleDeskFitCollapsed() {
      if (!_deskAutoWindowHeight) return;
      if (_deskFitCollapsed) {
        setDeskFitCollapsed(false);
        _deskTimelineFrame?.contentWindow?.postMessage({ type: "hub-refit" }, "*");
      } else {
        setDeskFitCollapsed(true);
      }
    }
    function pushDeskAutoWindowHeight() {
      _deskTimelineFrame?.contentWindow?.postMessage(
        { type: "hub-auto-window-height", on: _deskAutoWindowHeight, messageCount: _deskFitMessageCount },
        "*",
      );
    }
    function changeDeskFitMessageCount(delta) {
      if (!_deskAutoWindowHeight) return;
      _deskFitMessageCount = Math.max(1, _deskFitMessageCount + delta);
      pushDeskAutoWindowHeight();
      setStatus(`Fit · ${_deskFitMessageCount} message${_deskFitMessageCount === 1 ? "" : "s"}`);
    }
    function applyDeskFitHeightMin() {
      const invoke = getNativeInvoke();
      if (typeof invoke === "function") {
        invoke("set_fit_height_min", { enabled: _deskAutoWindowHeight })
          .catch((err) => setError("Fit Height minimum failed", err));
      }
    }
    function setDeskAutoWindowHeight(on) {
      const next = !!on;
      if (next === _deskAutoWindowHeight) return;
      _deskAutoWindowHeight = next;
      _deskLastFitTarget = 0;
      setDeskFitCollapsed(false);
      if (next) document.documentElement.dataset.autoWindowHeight = "1";
      else delete document.documentElement.dataset.autoWindowHeight;
      sessionStorage.setItem(DESK_AUTO_HEIGHT_KEY, next ? "1" : "0");
      if (_deskAutoWindowHeight) setDeskHubOpen(false);
      applyDeskFitHeightMin();
      pushDeskAutoWindowHeight();
    }
    function toggleDeskAutoWindowHeight() {
      if (_deskAutoWindowHeight) {
        setDeskAutoWindowHeight(false);
        applyDeskAlwaysOnTop(false);
        const invoke = getNativeInvoke();
        if (typeof invoke === "function") {
          invoke("set_window_height", { height: DESK_DEFAULT_WINDOW_HEIGHT * currentDeskTextSizePx() / DESK_TEXT_SIZE_DEFAULT }).catch((err) => {
            setError("Resize failed", err);
          });
        }
        return;
      }
      resetDeskTimelineView();
      _deskFitWidthSnapPending = true;
      setDeskAutoWindowHeight(true);
      applyDeskAlwaysOnTop(true);
    }
    function fitDeskWindowHeight(contentHeight, { restore = false } = {}) {
      if (!_deskAutoWindowHeight) return;
      if (_deskFitCollapsed) {
        if (!restore) return;
        setDeskFitCollapsed(false);
      }
      const invoke = getNativeInvoke();
      if (typeof invoke !== "function") return;
      const iframeH = _deskTimelineFrame.getBoundingClientRect().height;
      const overhead = Math.min(240, Math.max(0, window.innerHeight - iframeH));
      const target = Math.round(contentHeight + overhead);
      const snapWidth = _deskFitWidthSnapPending;
      _deskFitWidthSnapPending = false;
      if (!snapWidth && Math.abs(target - _deskLastFitTarget) < 4) return;
      _deskLastFitTarget = target;
      invoke("set_window_height", {
        height: target,
        compactWidthScale: snapWidth ? currentDeskTextSizePx() / DESK_TEXT_SIZE_DEFAULT : null,
      }).catch((err) => {
        setError("Fit Height failed", err);
      });
    }

    async function resetDeskWindowState() {
      showDeskHubList({ open: true });
      setDeskHubWidthAtDefaultTextSize(DESK_DEFAULT_HUB_WIDTH_AT_DEFAULT_TEXT_SIZE);
      setDeskAutoWindowHeight(false);
      applyDeskAlwaysOnTop(false);
      const invoke = getNativeInvoke();
      if (typeof invoke === "function") {
        try {
          await invoke("reset_window_geometry", { scale: currentDeskTextSizePx() / DESK_TEXT_SIZE_DEFAULT });
        } catch (err) {
          setError("Reset window failed", err);
        }
      }
      resetDeskTimelineView();
    }

    async function compactDeskWindowState(command = "compact_window_geometry", label = "Compact window") {
      setDeskHubOpen(false);
      setDeskAutoWindowHeight(false);
      applyDeskAlwaysOnTop(false);
      const invoke = getNativeInvoke();
      if (typeof invoke === "function") {
        try {
          await invoke(command, { scale: currentDeskTextSizePx() / DESK_TEXT_SIZE_DEFAULT });
        } catch (err) {
          setError(`${label} failed`, err);
        }
      }
      resetDeskTimelineView();
    }

    async function moveDeskWindowToSpot(command) {
      const invoke = getNativeInvoke();
      if (typeof invoke !== "function") return;
      try {
        await invoke(command);
      } catch (err) {
        setError("Move window failed", err);
      }
    }

    async function resizeDeskWindowAroundPane({ edge, delta, timelineDelta = delta, apply, rollback }) {
      const invoke = getNativeInvoke();
      const previousWidth = _deskTimelineFrame.clientWidth;
      _deskTimelineFrame.style.width = `${previousWidth}px`;
      const root = document.documentElement;
      const previousViewportWidth = root.getBoundingClientRect().width;
      const previousLeft = parseFloat(root.style.left);
      const waitForWidth = async (width) => {
        if (Math.abs(root.getBoundingClientRect().width - width) < 1) return;
        await new Promise((resolve) => {
          const observer = new ResizeObserver(() => {
            if (Math.abs(root.getBoundingClientRect().width - width) >= 1) return;
            observer.disconnect();
            resolve();
          });
          observer.observe(document.documentElement);
        });
      };
      try {
        root.style.width = `${previousViewportWidth + delta}px`;
        if (edge === "left") root.style.left = `${previousLeft - delta}px`;
        _deskTimelineFrame.style.width = `${previousWidth + timelineDelta}px`;
        apply();
        await waitForWidth(await invoke("resize_window_from_edge", { edge, delta }));
      } catch (error) {
        root.style.width = `${previousViewportWidth}px`;
        root.style.left = `${previousLeft}px`;
        rollback();
        throw error;
      } finally {
        _deskTimelineFrame.style.removeProperty("width");
      }
    }

    function toggleDeskHub() {
      if (_deskAutoWindowHeight) { void openDeskNativeTimelineSwitcher(); return; }
      setDeskHubOpen(!isDeskHubOpen());
    }

    function toggleDeskSideBar() {
      sendDeskSideBarCommand("");
    }

    async function toggleDeskHubOutward() {
      if (_deskAutoWindowHeight || _deskOutwardResizeInFlight || !getNativeInvoke()) return;
      const opening = !isDeskHubOpen();
      const width = currentDeskHubWidthPx();
      _deskOutwardResizeInFlight = true;
      try {
        await resizeDeskWindowAroundPane({
          edge: "left", delta: opening ? width : -width, timelineDelta: 0,
          apply: () => setDeskHubOpen(opening),
          rollback: () => setDeskHubOpen(!opening),
        });
      } catch (error) {
        setError("Toggle Hub outward failed", error);
      } finally {
        _deskOutwardResizeInFlight = false;
      }
    }

    function deskSideBarAvailable() {
      return !!_deskTimelineFrameLoadedUrl && _deskSideBarWidth > 0;
    }

    function deskSideBarIndependent() {
      return _deskAutoWindowHeight || _deskSideBarIndependent;
    }

    async function toggleDeskSideBarOutward() {
      if (deskSideBarIndependent() || !deskSideBarAvailable() || _deskOutwardResizeInFlight || !getNativeInvoke()) return;
      const edge = document.documentElement.dataset.sideBarPosition === "left" ? "left" : "right";
      _deskOutwardResizeInFlight = true;
      try {
        await _deskTimelineFrame.contentWindow.toggleSideBarOutward((delta, apply, rollback) =>
          resizeDeskWindowAroundPane({ edge, delta, apply, rollback }));
      } catch (error) {
        setError("Toggle side bar outward failed", error);
      } finally {
        _deskOutwardResizeInFlight = false;
      }
    }

    const forwardTimelineFileShortcut = (event) => {
      if (event.target instanceof Element && event.target.closest("input, textarea, [contenteditable='true']")) return false;
      const plain = event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey
        && (event.code === "KeyO" || event.code === "KeyY" || event.code === "KeyC");
      const copyPath = event.metaKey && event.altKey && !event.ctrlKey && event.code === "KeyC";
      const reveal = event.metaKey && event.altKey && !event.ctrlKey && !event.shiftKey && event.code === "KeyR";
      if (!plain && !copyPath && !reveal) return false;
      const win = _deskTimelineFrame?.contentWindow;
      if (!win) return false;
      const forwarded = new win.KeyboardEvent("keydown", {
        key: event.key,
        code: event.code,
        metaKey: event.metaKey,
        ctrlKey: event.ctrlKey,
        altKey: event.altKey,
        shiftKey: event.shiftKey,
        bubbles: true,
        cancelable: true,
      });
      return win.dispatchEvent(forwarded) === false;
    };
    window.addEventListener("keydown", (event) => {
      if (forwardTimelineFileShortcut(event)) {
        event.preventDefault();
        return;
      }
      if (event.metaKey && event.ctrlKey && !event.altKey && !event.shiftKey && event.code === "KeyT") {
        event.preventDefault();
        toggleDeskAlwaysOnTop();
        return;
      }
      if (event.metaKey && event.altKey) {
        if (!event.ctrlKey && !event.shiftKey && _deskAutoWindowHeight
          && (event.code === "BracketLeft" || event.code === "BracketRight")) {
          event.preventDefault();
          changeDeskFitMessageCount(event.code === "BracketRight" ? 1 : -1);
          return;
        }
        if (event.code === "KeyB") {
          event.preventDefault();
          toggleDeskHubOutward();
          return;
        }
        if (event.code === "KeyE") {
          event.preventDefault();
          if (event.shiftKey) sendDeskSideBarCommand("swap-git-repo");
          else toggleDeskSideBarOutward();
          return;
        }
        if (event.code === "KeyT") {
          event.preventDefault();
          dispatchDeskNativeMenuAction({ action: "openShell" });
          return;
        }
        if (event.code === "KeyL") {
          event.preventDefault();
          dispatchDeskNativeMenuAction({ action: "revealLog" });
          return;
        }
        if (event.code === "KeyO" && isNativeApp()) {
          event.preventDefault();
          if (event.shiftKey) openDeskHubInBrowser();
          else sendDeskTimelineAction("openInBrowser");
          return;
        }
        if (event.code === "KeyH") {
          event.preventDefault();
          void toggleDeskAutoWindowHeight();
          return;
        }
        if (event.code === "KeyM") {
          event.preventDefault();
          toggleDeskFitCollapsed();
          return;
        }
        if (event.code === "KeyR") {
          event.preventDefault();
          dispatchDeskNativeMenuAction({ action: "openFinder" });
          return;
        }
        if (event.code === "ArrowUp") {
          event.preventDefault();
          void moveDeskWindowToSpot("move_window_top");
          return;
        }
        if (event.code === "ArrowLeft") {
          event.preventDefault();
          void moveDeskWindowToSpot("move_window_top_left");
          return;
        }
        if (event.code === "ArrowRight") {
          event.preventDefault();
          void moveDeskWindowToSpot("move_window_top_right");
          return;
        }
        if (event.code === "ArrowDown") {
          event.preventDefault();
          void moveDeskWindowToSpot("move_window_center");
          return;
        }
      }
      if (event.metaKey && event.altKey && (event.code === "Digit0" || event.key === "0")) {
        event.preventDefault();
        void resetDeskWindowState();
        return;
      }
      if (event.metaKey && event.altKey && (event.code === "Digit9" || event.key === "9")) {
        event.preventDefault();
        void compactDeskWindowState();
        return;
      }
      if (event.metaKey && event.altKey && (event.code === "Digit8" || event.key === "8")) {
        event.preventDefault();
        void compactDeskWindowState("mini_window_geometry", "mini window");
        return;
      }
      if (event.metaKey && event.code === "Comma") {
        event.preventDefault();
        void openAppearanceMenu();
        return;
      }
      if (event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey && event.code === "Period") {
        event.preventDefault();
        openDeskTimelineHeaderMenu();
        return;
      }
      if (event.metaKey && !event.altKey && event.code === "KeyB") {
        event.preventDefault();
        toggleDeskHub();
        return;
      }
      if (event.metaKey && event.shiftKey && !event.altKey && event.code === "KeyE") {
        event.preventDefault();
        sendDeskSideBarCommand("swap");
        return;
      }
      if (event.metaKey && !event.altKey && !event.shiftKey && event.code === "KeyE") {
        event.preventDefault();
        if (event.ctrlKey) sendDeskSideBarCommand("independent");
        else toggleDeskSideBar();
        return;
      }
      if (event.metaKey && !event.altKey && !event.shiftKey && !event.ctrlKey && event.code === "KeyT") {
        event.preventDefault();
        dispatchDeskNativeMenuAction({ action: "openPane" });
        return;
      }
      if (event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey && event.code === "KeyF") {
        event.preventDefault();
        sendDeskTimelineAction("search");
        return;
      }
      if (event.metaKey && event.shiftKey && !event.altKey && !event.ctrlKey && event.code === "KeyR") {
        event.preventDefault();
        triggerDeskHubReload();
        return;
      }
      if (event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey && event.code === "KeyN") {
        event.preventDefault();
        void startDeskNewTimelineFlow();
        return;
      }
      if (event.metaKey && !event.altKey && !event.ctrlKey && !event.shiftKey && /^Digit[1-9]$/.test(event.code || "")) {
        event.preventDefault();
        switchToDeskActiveTimeline(Number(event.code.slice(5)) - 1);
        return;
      }
      if (event.metaKey && event.shiftKey && !event.altKey && !event.ctrlKey && event.code === "KeyP") {
        event.preventDefault();
        postDeskTimelineFrameMessage({ type: "toggle-git-pin" });
        return;
      }
      if (!event.metaKey || event.ctrlKey) return;
      if (event.code === "Equal" || event.code === "Semicolon" || event.key === "=" || event.key === "+") {
        event.preventDefault();
        applyDeskTextSizeAndBroadcast(currentDeskTextSizePx() + 1);
      } else if (event.code === "Minus" || event.key === "-" || event.key === "_") {
        event.preventDefault();
        applyDeskTextSizeAndBroadcast(currentDeskTextSizePx() - 1);
      } else if (event.code === "Digit0" || event.key === "0") {
        event.preventDefault();
        applyDeskTextSizeAndBroadcast(DESK_TEXT_SIZE_DEFAULT);
      }
    });

    function openDeskHubInBrowser() {
      getNativeInvoke()?.("open_external_url", { url: `${window.location.origin}/` })
        .catch((err) => setError("Browser open failed", err));
    }

    function openBrowserAppearanceMenu() {
      const run = (detail) => window.dispatchEvent(new CustomEvent("native-menu-action", { detail }));
      const current = document.documentElement.dataset.themeDesktop || "dark";
      const submenus = {
        theme: ["system", "light", "dark"].map((theme) => ({
          value: theme,
          label: `${theme === current ? "✓ " : ""}${theme[0].toUpperCase()}${theme.slice(1)}`,
          detail: { action: "theme", theme },
        })),
        sidePanels: [
          { value: "toggleHub", label: "Toggle Hub" },
          { value: "toggleSideBar", label: "Toggle Side Bar", disabled: !deskSideBarAvailable() },
          { value: "swapSideBarPosition", label: "Swap Side Bar Side", disabled: !deskSideBarAvailable() },
          { value: "swapGitRepoPosition", label: "Swap Git and Workspace", disabled: !deskSideBarAvailable() },
        ],
        timeline: [
          { value: "messagePrevious", label: "Previous Message" },
          { value: "messageNext", label: "Next Message" },
          { value: "messageJumpTop", label: "Jump to Top" },
          { value: "messageJumpBottom", label: "Jump to Bottom" },
          { value: "", label: "For the selected target", disabled: true },
          { value: "targetMessagePrevious", label: "Previous Message" },
          { value: "targetMessageNext", label: "Next Message" },
        ],
      };
      const titles = { theme: "Theme", sidePanels: "Side Panels", timeline: "Timeline" };
      openMenuSelect(_deskSettingsBtn, "Settings", [
        { value: "theme", label: "Theme" },
        { value: "actual", label: "Reset Zoom", disabled: currentDeskTextSizePx() === DESK_TEXT_SIZE_DEFAULT },
        { value: "increase", label: "Zoom In" },
        { value: "decrease", label: "Zoom Out" },
        { value: "timeline", label: "Timeline" },
        { value: "sidePanels", label: "Side Panels" },
      ], (value) => {
        if (!submenus[value]) {
          run({ action: "textSize", mode: value });
          return;
        }
        openMenuSelect(_deskSettingsBtn, titles[value], submenus[value], (picked) => {
          const item = submenus[value].find((entry) => entry.value === picked);
          run(item.detail || { action: picked });
        });
      });
    }

    async function openAppearanceMenu() {
      const invoke = getNativeInvoke();
      if (typeof invoke !== "function") {
        openBrowserAppearanceMenu();
        return;
      }
      const rect = _deskSettingsBtn.getBoundingClientRect();
      _deskSettingsBtn.classList.add("is-active");
      try {
        await invoke("show_appearance_menu", {
          payload: {
            x: Math.round(rect.left || 0),
            y: Math.round((rect.bottom || 0) + 2),
            themeDesktop: document.documentElement.dataset.themeDesktop || "dark",
            textSize: currentDeskTextSizePx(),
            textSizeDefault: DESK_TEXT_SIZE_DEFAULT,
            alwaysOnTop: _deskAlwaysOnTop,
            autoWindowHeight: _deskAutoWindowHeight,
            fitCollapsed: _deskFitCollapsed,
            fitMessageCount: _deskFitMessageCount,
            sideBarAvailable: deskSideBarAvailable(),
            sideBarIndependent: deskSideBarIndependent(),
          },
        });
      } catch (err) {
        setError("Settings menu failed", err);
      } finally {
        _deskSettingsBtn.classList.remove("is-active");
      }
    }
