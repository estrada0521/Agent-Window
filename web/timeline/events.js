__INCLUDE:../event-stream.js__
    let timelineEventsOpened = false;
    let timelineEventsReconnecting = false;
    const notifyWorktreesChanged = async () => {
      try {
        await fetchGitWorktreeState();
        document.dispatchEvent(new CustomEvent("git-worktrees-changed"));
      } catch (err) { setError("Failed to load repositories", err); }
    };
    openEventStream(withTimelineBase("/events"), {
      messages: () => { void refresh(); },
      state: () => { void refreshTimelineState(); },
      files: handleWorkspaceFilesChanged,
      worktrees: notifyWorktreesChanged,
      "git-follow": async (event) => {
        const revision = ++gitFollowRevision;
        const tree = JSON.parse(event.data);
        if (!gitFollow() || tree === gitTree()) return;
        try {
          const { worktrees } = await fetchGitWorktreeState();
          if (revision === gitFollowRevision && gitFollow() && tree !== gitTree()) applyFollowTree(tree, worktrees);
        } catch (err) {
          if (revision === gitFollowRevision) setError("Worktrees unavailable", err);
        }
      },
      git: (event) => {
        if (JSON.parse(event.data) === gitTree()) handleWorkspaceGitChanged();
      },
      "native-log-failed": (event) => {
        const { agent, detail } = JSON.parse(event.data);
        setError(`Failed to identify ${agent}’s native log`, detail);
      },
      "hud-error": (event) => { setError(JSON.parse(event.data)); },
      failure: (event) => { setError("Update failed", JSON.parse(event.data)); },
      open: () => {
        timelineEventsReconnecting = false;
        setResidentError("disconnected", "");
        if (!timelineEventsOpened) {
          timelineEventsOpened = true;
          return;
        }
        void refresh();
        void refreshTimelineState();
        handleWorkspaceFilesChanged();
        notifyWorktreesChanged();
        handleWorkspaceGitChanged();
      },
      error: () => {
        if (timelineEventsReconnecting) setResidentError("disconnected", "Disconnected");
        timelineEventsReconnecting = true;
      },
    });
