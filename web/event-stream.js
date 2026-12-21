    const EVENT_STREAM_SILENCE_MS = 45000;
    const openEventStream = (url, listeners) => {
      let source = null;
      let lastHeard = 0;
      const connect = () => {
        source?.close();
        source = new EventSource(url);
        lastHeard = Date.now();
        source.addEventListener("keepalive", () => { lastHeard = Date.now(); });
        for (const [name, listener] of Object.entries(listeners)) {
          source.addEventListener(name, (event) => {
            if (name !== "error") lastHeard = Date.now();
            listener(event);
          });
        }
      };
      connect();
      const watchdog = setInterval(() => {
        if (Date.now() - lastHeard > EVENT_STREAM_SILENCE_MS) connect();
      }, EVENT_STREAM_SILENCE_MS / 3);
      return () => {
        clearInterval(watchdog);
        source.close();
      };
    };
