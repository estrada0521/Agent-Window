__INCLUDE:../event-stream.js__
    const SERVER_INSTANCE_SEED = "__SERVER_INSTANCE__";
    const startHubTimelineMessagesEvents = (refreshTimelines) => {
      let opened = false;
      return openEventStream("/timeline-messages-events", {
        messages: () => { void refreshTimelines(); },
        open: () => {
          if (opened) void refreshTimelines();
          opened = true;
        },
      });
    };
