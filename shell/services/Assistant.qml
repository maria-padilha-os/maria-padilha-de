pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io
import Caelestia.I18n
import Caelestia.Config
import qs.services
import qs.utils

Singleton {
    id: root

    property bool ready: false
    property bool streaming: false
    property string phase: "idle"
    property string phaseDetail: ""
    property int reconnectAttempt: 0
    property string error: ""
    property string activity: ""
    property string pendingQuestion: ""
    property var pendingQuestionOptions: []
    property var activityLog: []
    property string lastStop: ""
    property int messageRevision: 0
    property string selectedModel: ""
    property string reasoningEffort: ""
    property var lastUsage: ({})
    property list<var> models: []
    property list<var> roots: []
    property list<var> sessions: []
    property list<var> agentSessions: []
    property string defaultSessionId: ""
    property bool viewingAgent: false
    property string sessionId: ""
    property string sessionTitle: ""
    property bool sessionOwned: false
    property string draft: ""
    property list<var> messages: []
    property var allMessages: []
    property int visibleHistory: 8
    property int historyBefore: 0
    property int historyTotal: 0
    property bool loadingOlder: false
    property var sessionCache: ({})
    property var sessionCacheOrder: []
    property int nextId: 1
    property int activeId: -1
    property bool started: false
    property bool stopping: false
    readonly property string backendBinary: Quickshell.env("PADILHA_DSH_BIN") || "padilha-dsh"
    readonly property string configDir: (Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")) + "/padilha"
    readonly property string pinsPath: configDir + "/dsh-pinned.json"
    readonly property string aliasesPath: configDir + "/dsh-session-aliases.json"
    readonly property string archivedPath: configDir + "/dsh-session-archived.json"
    property var pinned: []
    property var aliases: ({})
    property var archived: []

    signal sessionsRequested()
    signal closeRequested()
    signal historyOlderLoaded()

    readonly property bool reconnecting: phase === "reconnecting"
    readonly property string phaseLabel: {
        switch (root.phase) {
        case "sending": return Tr.tr("Sending…");
        case "thinking": return Tr.tr("Thinking…");
        case "streaming": return Tr.tr("Receiving the answer…");
        case "awaiting": return Tr.tr("Waiting for your answer");
        case "reconnecting": return Tr.tr("Reconnecting…");
        case "error": return Tr.tr("Error");
        default: return Tr.tr("Ready");
        }
    }
    readonly property bool awaitingAnswer: phase === "awaiting"
    readonly property int firstReplyTimeout: {
        const value = Number(Quickshell.env("PADILHA_DSH_FIRST_REPLY_MS") || 30000);
        return Number.isFinite(value) && value > 0 ? value : 30000;
    }
    readonly property int turnTimeout: {
        const value = Number(Quickshell.env("PADILHA_DSH_TURN_TIMEOUT_MS") || 180000);
        return Number.isFinite(value) && value > 0 ? value : 180000;
    }
    readonly property bool configured: models.length > 0
    readonly property string rootsLabel: roots.length === 0 ? Tr.tr("No folders granted") : Tr.trN("%n folder granted", "%n folders granted", roots.length)
    readonly property string sessionLabel: {
        const alias = root.aliases[root.sessionId];
        if (typeof alias === "string" && alias.length > 0)
            return alias;
        return sessionTitle.length > 0 ? sessionTitle : Tr.tr("No DSH session");
    }
    readonly property string modelLabel: {
        const model = models.find(m => m.id === selectedModel);
        return model ? model.name : Tr.tr("DeepSeek Harness");
    }
    readonly property bool speakReplies: AssistantSettings.speakReplies
    // DSH records provider usage and the route's context window. Until the
    // first turn reports them, fall back to the visible-transcript estimate.
    property int contextTokens: 0
    property int contextWindow: 0
    readonly property int contextLimit: {
        if (root.contextWindow > 0)
            return root.contextWindow;
        const value = Number(Quickshell.env("PADILHA_DSH_CONTEXT_LIMIT") || 128000);
        return Number.isFinite(value) && value > 0 ? value : 128000;
    }
    readonly property int estimatedContextTokens: {
        if (root.contextTokens > 0)
            return root.contextTokens;
        let chars = 0;
        for (const message of root.messages)
            chars += String(message.text || "").length;
        return Math.ceil(chars / 4);
    }
    readonly property real contextRatio: Math.max(0, Math.min(1, root.estimatedContextTokens / root.contextLimit))
    readonly property string contextLabel: Tr.tr("Estimated context: %1%").arg(Math.round(root.contextRatio * 100))
    readonly property int cachePercent: {
        const usage = root.lastUsage || {};
        const cacheRead = Number(usage.cacheReadTokens || 0);
        const total = Number(usage.inputTokens || 0) + cacheRead + Number(usage.cacheWriteTokens || 0);
        return total > 0 ? Math.round(cacheRead / total * 100) : -1;
    }
    readonly property string cacheLabel: root.cachePercent >= 0 ? Tr.tr("cache %1%").arg(root.cachePercent) : ""

    function setPhase(next: string, detail): void {
        root.phase = next;
        if (detail !== undefined)
            root.phaseDetail = String(detail || "");
    }

    function startTurnTimers(): void {
        firstReplyTimer.restart();
        turnTimer.restart();
    }

    function stopTurnTimers(): void {
        firstReplyTimer.stop();
        turnTimer.stop();
    }

    function finishTurn(stop): void {
        root.stopTurnTimers();
        root.activeId = -1;
        root.activity = "";
        root.lastStop = stop;
        root.phase = root.pendingQuestion.length > 0 ? "awaiting" : "idle";
        // Publish the stop reason before the streaming property changes: UI
        // handlers react to that signal and need the final phase/stop pair.
        root.streaming = false;
        root.snapshotSession();
        root.refreshSessions();
        root.refreshAgents();
    }

    function failSlowTurn(message: string): void {
        if (!root.streaming)
            return;
        root.error = message;
        root.lastStop = "timeout";
        if (root.started) {
            try {
                process.write(JSON.stringify({ cmd: "cancel", id: root.activeId }) + "\n");
            } catch (e) {
            }
        }
        root.updateMessage(root.activeId, {
            text: message,
            streaming: false,
            error: true,
        });
        root.finishTurn("timeout");
        root.phase = "error";
    }

    function scheduleReconnect(): void {
        if (root.stopping)
            return;
        root.reconnectAttempt++;
        root.ready = false;
        root.phase = "reconnecting";
        root.error = Tr.tr("DSH backend disconnected. Reconnecting…");
        if (root.reconnectAttempt > 5) {
            root.phase = "error";
            root.error = Tr.tr("DSH backend unavailable. Try again later.");
            return;
        }
        reconnectTimer.interval = Math.min(30000, 1000 * Math.pow(2, root.reconnectAttempt - 1));
        reconnectTimer.restart();
    }

    function restartBackend(): void {
        root.stopping = false;
        root.reconnectAttempt = 0;
        root.error = "";
        root.ready = false;
        root.phase = "reconnecting";
        root.started = true;
        reconnectTimer.interval = 250;
        reconnectTimer.restart();
    }

    function notifyReply(title: string, body: string, urgent: bool): void {
        const screen = ShellState.forActive();
        if (!screen || screen.assistant)
            return;
        const gif = Paths.absolutePath(Config.paths.sessionGif);
        const preview = String(body || "").replace(/\s+/g, " ").trim().slice(0, 180);
        const args = [
            "notify-send",
            "--app-name=Padilha",
            "--icon=" + gif,
            "--hint=string:image-path:" + gif,
            "--action=assistant-open=Open",
            "--expire-time=5000",
            urgent ? "--urgency=critical" : "--urgency=normal",
            "Padilha",
            title
        ];
        if (preview.length > 0)
            args.push(preview);
        Quickshell.execDetached(args);
    }

    function handle(line: string): void {
        let event;
        try {
            event = JSON.parse(line);
        } catch (e) {
            return;
        }
        if (!event || typeof event !== "object")
            return;

        switch (event.type) {
        case "ready":
            root.ready = true;
            root.phase = "idle";
            root.reconnectAttempt = 0;
            root.error = "";
            // A backend can finish starting while the user has already sent
            // into the restored session. Never replace that in-flight message
            // list with a late default history snapshot.
            if (root.streaming)
                break;
            root.activity = "";
            root.activityLog = [];
            root.pendingQuestion = "";
            root.lastStop = "";
            root.models = event.models || [];
            root.roots = event.roots || [];
            root.selectedModel = root.selectedModel || (root.models[0]?.id ?? "");
            root.sessions = event.sessions || [];
            root.defaultSessionId = event.defaultSessionId || event.sessionId || "";
            root.refreshAgents();
            root.sessionId = event.sessionId || "";
            root.sessionTitle = event.sessionTitle || "";
            root.sessionOwned = !!event.sessionOwned;
            root.contextTokens = Number(event.context?.tokens || 0);
            root.contextWindow = Number(event.context?.window || 0);
            root.reasoningEffort = event.reasoningEffort || root.reasoningEffort;
            root.lastUsage = event.context?.usage || ({});
            root.setHistory(event.history, true, Number(event.historyBefore || 0), Number(event.historyTotal || 0));
            const savedSession = AssistantSettings.lastSessionId;
            if (savedSession.length > 0 && savedSession !== root.sessionId && root.sessions.some(session => session.id === savedSession)) {
                root.viewingAgent = savedSession !== root.defaultSessionId;
                Qt.callLater(() => root.selectSession(savedSession));
            }
            root.error = "";
            break;
        case "sessions":
            root.sessions = event.sessions || [];
            break;
        case "subagents":
            root.handleSubagents(event.agents || []);
            break;
        case "historyOlder": {
            if (event.sessionId && event.sessionId !== root.sessionId)
                break;
            const older = Array.isArray(event.history) ? event.history : [];
            const mapped = older
                .filter(entry => entry && (entry.role === "user" || entry.role === "assistant") && typeof entry.text === "string" && entry.text.length > 0)
                .map(entry => ({
                    id: "history-" + (Number.isInteger(entry.index) ? entry.index : 0),
                    historyIndex: Number.isInteger(entry.index) ? entry.index : 0,
                    role: entry.role,
                    text: entry.text,
                    streaming: false,
                    rich: false,
                }));
            const known = new Set(root.allMessages.map(message => message.id));
            const merged = mapped.filter(message => !known.has(message.id)).concat(root.allMessages);
            root.allMessages = merged;
            root.visibleHistory = merged.length;
            root.historyBefore = Number(event.historyBefore || 0);
            root.historyTotal = Number(event.historyTotal || merged.length);
            root.loadingOlder = false;
            root.messages = merged;
            root.historyOlderLoaded();
            break;
        }
        case "history":
            // A load for a tab that was just closed can arrive after the user
            // moved back to Padilha. It must not replace the active transcript.
            if (event.sessionId && event.sessionId !== root.sessionId)
                break;
            // A session load can be slower than the user's next prompt. Its
            // snapshot must not wipe the user message that is already streaming.
            if (root.streaming)
                break;
            root.activity = "";
            root.activityLog = [];
            root.pendingQuestion = "";
            root.lastStop = "";
            root.sessionId = event.sessionId || root.sessionId;
            root.sessionTitle = event.sessionTitle || "";
            root.sessionOwned = !!event.sessionOwned;
            root.messages = [];
            root.contextTokens = Number(event.context?.tokens || 0);
            root.contextWindow = Number(event.context?.window || 0);
            root.reasoningEffort = event.reasoningEffort || root.reasoningEffort;
            root.lastUsage = event.context?.usage || ({});
            root.setHistory(event.history, true, Number(event.historyBefore || 0), Number(event.historyTotal || 0));
            root.streaming = false;
            root.activeId = -1;
            root.snapshotSession();
            break;
        case "new":
            root.activity = "";
            root.activityLog = [];
            root.pendingQuestion = "";
            root.lastStop = "";
            root.sessionId = event.sessionId || "";
            if (root.sessionId.length > 0)
                AssistantSettings.lastSessionId = root.sessionId;
            root.sessionTitle = "";
            root.sessionOwned = false;
            root.messages = [];
            root.allMessages = [];
            root.visibleHistory = 8;
            root.historyBefore = 0;
            root.historyTotal = 0;
            root.loadingOlder = false;
            root.contextTokens = 0;
            root.contextWindow = 0;
            root.error = "";
            break;
        case "session":
            root.sessionId = event.sessionId || root.sessionId;
            if (root.sessionId.length > 0)
                AssistantSettings.lastSessionId = root.sessionId;
            root.sessionTitle = event.sessionTitle || root.sessionTitle;
            root.sessionOwned = !!event.sessionOwned;
            root.reasoningEffort = event.reasoningEffort || root.reasoningEffort;
            if (root.sessionTitle.length > 0 && root.sessionId.length > 0) {
                const current = { id: root.sessionId, title: root.sessionTitle, updated: Date.now(), owned: root.sessionOwned };
                const index = root.sessions.findIndex(s => s.id === root.sessionId);
                const next = root.sessions.slice();
                if (index >= 0)
                    next[index] = Object.assign({}, next[index], current);
                else
                    next.unshift(current);
                root.sessions = next;
            }
            break;
        case "usage":
            root.lastUsage = event.usage || ({});
            root.contextTokens = Number(event.usage?.inputTokens || 0) + Number(event.usage?.cacheReadTokens || 0) + Number(event.usage?.cacheWriteTokens || 0);
            if (Number(event.contextWindow || 0) > 0)
                root.contextWindow = Number(event.contextWindow);
            break;
        case "context":
            if (Number(event.contextWindow || 0) > 0)
                root.contextWindow = Number(event.contextWindow);
            break;
        case "activity":
            if (event.id === root.activeId) {
                const text = event.text || "";
                if (root.streaming) {
                    root.phase = "thinking";
                    firstReplyTimer.stop();
                }
                root.activity = text;
                if (text.length > 0 && root.activityLog[root.activityLog.length - 1] !== text) {
                    const log = root.activityLog.slice();
                    log.push(text);
                    if (log.length > 30)
                        log.shift();
                    root.activityLog = log;
                }
            }
            break;
        case "question":
            if (event.id === root.activeId) {
                root.pendingQuestion = String(event.text || "").trim();
                root.pendingQuestionOptions = event.options || [];
            }
            break;
        case "assistant": {
            if (event.id !== root.activeId)
                return;
            root.updateMessage(event.id, {
                text: event.text || "",
                streaming: true,
            });
            root.phase = "streaming";
            firstReplyTimer.stop();
            root.activity = Tr.tr("Writing the answer…");
            break;
        }
        case "done": {
            if (event.id !== root.activeId)
                return;
            const previous = root.allMessages.find(m => m.id === event.id);
            root.updateMessage(event.id, {
                text: event.text || (previous ? previous.text : ""),
                streaming: false,
                cancelled: event.stop === "cancelled",
            });
            root.finishTurn(event.stop || "complete");
            if (event.stop !== "cancelled" && (event.text || "").trim().length > 0)
                root.notifyReply(Tr.tr("Resposta pronta"), event.text, false);
            if (root.speakReplies && (event.text || "").trim().length > 0)
                Quickshell.execDetached(["padilha-voice", "speak", "--", event.text]);
            break;
        }
        case "error": {
            if (event.id !== undefined && event.id !== root.activeId)
                return;
            root.error = event.message || Tr.tr("DSH request failed");
            root.updateMessage(root.activeId, {
                text: root.error,
                streaming: false,
                error: true,
            });
            root.stopTurnTimers();
            root.lastStop = "error";
            root.streaming = false;
            root.activeId = -1;
            root.phase = "error";
            root.activity = "";
            root.notifyReply(Tr.tr("Padilha precisa de atenção"), root.error, true);
            break;
        }
        }
    }

    function isPinned(id: string): bool {
        return root.pinned.indexOf(id) !== -1;
    }

    function isArchived(id: string): bool {
        return root.archived.indexOf(id) !== -1;
    }

    function sessionTitleFor(id: string, fallback: string): string {
        const alias = root.aliases[id];
        if (typeof alias === "string" && alias.length > 0)
            return alias;
        return fallback || "";
    }

    function loadSessionMeta(): void {
        try {
            const parsed = JSON.parse(aliasesFile.text());
            root.aliases = parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : ({});
        } catch (e) {
            root.aliases = ({});
        }
        try {
            const parsed = JSON.parse(archivedFile.text());
            root.archived = Array.isArray(parsed) ? parsed.filter(id => typeof id === "string") : [];
        } catch (e) {
            root.archived = [];
        }
    }

    function renameSession(id: string, title: string): void {
        if (!id)
            return;
        const next = Object.assign({}, root.aliases);
        const value = String(title || "").trim();
        if (value.length > 0)
            next[id] = value;
        else
            delete next[id];
        root.aliases = next;
        aliasesFile.setText(JSON.stringify(next) + "\n");
    }

    function toggleArchived(id: string): void {
        if (!id)
            return;
        const next = root.archived.slice();
        const index = next.indexOf(id);
        if (index >= 0)
            next.splice(index, 1);
        else
            next.push(id);
        root.archived = next;
        archivedFile.setText(JSON.stringify(next) + "\n");
    }

    function loadPins(): void {
        let ids = [];
        try {
            const parsed = JSON.parse(pinsFile.text());
            if (Array.isArray(parsed))
                ids = parsed.filter(id => typeof id === "string");
        } catch (e) {
            ids = [];
        }
        root.pinned = ids;
    }

    function togglePin(id: string): void {
        if (!id)
            return;
        const next = root.pinned.slice();
        const index = next.indexOf(id);
        if (index >= 0)
            next.splice(index, 1);
        else
            next.push(id);
        root.pinned = next;
        pinsFile.setText(JSON.stringify(next) + "\n");
    }

    FileView {
        id: pinsFile

        path: root.pinsPath
        preload: true
        watchChanges: true
        atomicWrites: true
        printErrors: false
        onLoaded: root.loadPins()
        onTextChanged: root.loadPins()
    }

    FileView {
        id: aliasesFile

        path: root.aliasesPath
        preload: true
        watchChanges: true
        atomicWrites: true
        printErrors: false
        onLoaded: root.loadSessionMeta()
        onTextChanged: root.loadSessionMeta()
    }

    FileView {
        id: archivedFile

        path: root.archivedPath
        preload: true
        watchChanges: true
        atomicWrites: true
        printErrors: false
        onLoaded: root.loadSessionMeta()
        onTextChanged: root.loadSessionMeta()
    }

    function syncVisibleMessages(): void {
        const count = Math.max(8, Math.min(root.visibleHistory, root.allMessages.length));
        root.visibleHistory = count;
        root.messages = root.allMessages.slice(-count);
    }

    function updateMessage(id, patch): void {
        const index = root.allMessages.findIndex(message => message.id === id);
        if (index < 0)
            return;
        // Replace the row and publish the array again. The ListView keeps a
        // copy of the model entries, so mutating an object in place can leave
        // a streamed answer invisible until the session is reopened.
        const all = root.allMessages.slice();
        all[index] = Object.assign({}, all[index], patch);
        root.allMessages = all;
        root.messages = all.slice(-root.visibleHistory);
        root.messageRevision += 1;
    }

    function deleteMessage(id): void {
        if (!id || root.streaming)
            return;
        root.allMessages = root.allMessages.filter(message => String(message.id) !== String(id));
        root.visibleHistory = root.allMessages.length;
        root.messages = root.allMessages;
        root.snapshotSession();
    }

    function expandMessage(id): void {
        if (!id)
            return;
        root.updateMessage(id, { rich: true });
    }

    function loadOlder(): void {
        if (root.historyBefore <= 0 || root.loadingOlder || root.sessionId.length === 0)
            return;
        root.loadingOlder = true;
        process.write(JSON.stringify({
            cmd: "older",
            sessionId: root.sessionId,
            before: root.historyBefore,
            limit: 40,
        }) + "\n");
    }

    function snapshotSession(): void {
        if (root.sessionId.length === 0)
            return;
        const cache = Object.assign({}, root.sessionCache);
        cache[root.sessionId] = {
            messages: root.messages,
            allMessages: root.allMessages,
            visibleHistory: root.visibleHistory,
            historyBefore: root.historyBefore,
            historyTotal: root.historyTotal,
            sessionTitle: root.sessionTitle,
            sessionOwned: root.sessionOwned,
            contextTokens: root.contextTokens,
            contextWindow: root.contextWindow,
            lastUsage: root.lastUsage,
        };
        let order = root.sessionCacheOrder.filter(id => id !== root.sessionId);
        order.push(root.sessionId);
        while (order.length > 10) {
            const oldest = order.shift();
            delete cache[oldest];
        }
        root.sessionCache = cache;
        root.sessionCacheOrder = order;
    }

    function restoreSession(id: string): bool {
        const entry = root.sessionCache[id];
        if (!entry || !entry.allMessages || entry.allMessages.length === 0)
            return false;
        root.sessionId = id;
        root.sessionTitle = entry.sessionTitle || "";
        root.sessionOwned = !!entry.sessionOwned;
        root.allMessages = entry.allMessages ? entry.allMessages : (entry.messages ? entry.messages : []);
        root.visibleHistory = Number(entry.visibleHistory || Math.max(8, root.allMessages.length));
        root.historyBefore = Number(entry.historyBefore || 0);
        root.historyTotal = Number(entry.historyTotal || root.allMessages.length);
        root.messages = root.allMessages.slice(-root.visibleHistory);
        root.contextTokens = Number(entry.contextTokens || 0);
        root.contextWindow = Number(entry.contextWindow || 0);
        root.lastUsage = entry.lastUsage || ({});
        root.error = "";
        root.activity = "";
        root.activityLog = [];
        root.lastStop = "";
        let order = root.sessionCacheOrder.filter(item => item !== id);
        order.push(id);
        root.sessionCacheOrder = order;
        return true;
    }

    function setHistory(entries: var, replace: bool, before: int, total: int): void {
        if (!replace && root.messages.length > 0)
            return;
        if (!Array.isArray(entries))
            return;
        // Keep the whole stack in memory, but render only the recent window.
        // "Carregar anteriores" expands the window in batches.
        const restored = entries
            .filter(entry => entry && (entry.role === "user" || entry.role === "assistant") && typeof entry.text === "string" && entry.text.length > 0)
            .map((entry, index) => ({
                id: "history-" + (Number.isInteger(entry.index) ? entry.index : index),
                historyIndex: Number.isInteger(entry.index) ? entry.index : index,
                role: entry.role,
                text: entry.text,
                streaming: false,
                rich: false,
            }));
        root.allMessages = restored;
        root.visibleHistory = restored.length;
        root.historyBefore = Number(before || 0);
        root.historyTotal = Number(total || restored.length);
        root.syncVisibleMessages();
    }

    function appendNotice(text: string): void {
        root.allMessages = root.allMessages.concat([
            { id: "notice-" + root.nextId++, role: "notice", text: text, streaming: false },
        ]);
        root.visibleHistory = Math.max(root.visibleHistory, 8);
        root.syncVisibleMessages();
    }

    function handleCommand(command: string): void {
        const name = command.split(/\s+/, 1)[0].toLowerCase();
        switch (name) {
        case "/new":
        case "/clear":
            root.newChat();
            break;
        case "/resume":
            root.sessionsRequested();
            break;
        case "/stop":
            root.cancel();
            break;
        case "/quit":
            root.closeRequested();
            break;
        case "/help":
            root.appendNotice(Tr.tr("Widget commands: /new, /clear, /resume, /stop, /quit. DSH commands such as /btw and /compact require dsh-tui."));
            break;
        default:
            root.error = Tr.tr("Unknown widget command. Use /help, or run DSH commands in dsh-tui.");
            break;
        }
    }

    function send(text, attachments) {
        if (!attachments)
            attachments = [];
        text = text.trim();
        if (text.startsWith("/")) {
            root.handleCommand(text);
            return;
        }
        if ((!text && attachments.length === 0) || root.streaming || !root.ready)
            return;
        if (root.sessionOwned) {
            root.error = Tr.tr("This session is open in dsh-tui. Close it there or start a new chat.");
            return;
        }
        if (!root.configured) {
            root.error = Tr.tr("DSH is not ready");
            return;
        }

        const id = root.nextId++;
        const names = attachments.map(path => String(path).split("/").pop());
        const shown = text + (names.length > 0 ? (text.length > 0 ? "\n\n" : "") + Tr.tr("Attached: %1").arg(names.join(", ")) : "");
        root.allMessages = root.allMessages
            .map(message => message.role === "assistant" ? Object.assign({}, message, { rich: false }) : message)
            .concat([
                { id: id + "-user", role: "user", text: shown, streaming: false, attachments: attachments, rich: false },
                { id: id, role: "assistant", text: "", streaming: true, rich: true },
            ]);
        root.visibleHistory = root.allMessages.length;
        root.syncVisibleMessages();
        root.activeId = id;
        root.streaming = true;
        root.phase = "sending";
        root.phaseDetail = "";
        root.startTurnTimers();
        if (root.sessionId.length > 0)
            AssistantSettings.lastSessionId = root.sessionId;
        root.activity = Tr.tr("Thinking…");
        root.activityLog = [root.activity];
        root.pendingQuestion = "";
        root.pendingQuestionOptions = [];
        root.lastStop = "";
        root.error = "";
        Qt.callLater(() => process.write(JSON.stringify({
            cmd: "chat",
            id: id,
            sessionId: root.sessionId,
            text: text,
            attachments: attachments,
        }) + "\n"));
    }

    function cancel(): void {
        if (!root.streaming)
            return;
        process.write(JSON.stringify({ cmd: "cancel", id: root.activeId }) + "\n");
        root.updateMessage(root.activeId, { streaming: false, cancelled: true });
        root.lastStop = "cancelled";
        root.stopTurnTimers();
        root.streaming = false;
        root.activeId = -1;
        root.phase = "idle";
        root.activity = "";
    }

    function cancelOrClose(): void {
        if (root.streaming)
            root.cancel();
    }

    function newChat(): void {
        root.snapshotSession();
        Quickshell.execDetached(["padilha-voice", "stop"]);
        if (root.streaming)
            root.cancel();
        if (root.started)
            process.write(JSON.stringify({ cmd: "new_chat" }) + "\n");
        root.sessionId = "";
        root.sessionTitle = "";
        root.sessionOwned = false;
        root.pendingQuestion = "";
        root.messages = [];
        root.allMessages = [];
        root.visibleHistory = 8;
        root.historyBefore = 0;
        root.historyTotal = 0;
        root.loadingOlder = false;
        AssistantSettings.lastSessionId = "";
        root.contextTokens = 0;
        root.contextWindow = 0;
        root.error = "";
        root.activityLog = [];
        root.activity = "";
        root.lastStop = "";
        root.phase = "idle";
        root.stopTurnTimers();
        root.viewingAgent = false;
    }

    function selectSession(id: string, asAgent): void {
        if (!id)
            return;
        AssistantSettings.lastSessionId = id;
        if (root.streaming || (id === root.sessionId && root.allMessages.length > 0))
            return;
        root.snapshotSession();
        const isAgent = asAgent === undefined ? root.agentSessions.some(agent => agent.id === id) : !!asAgent;
        root.viewingAgent = isAgent;
        if (root.restoreSession(id))
            return;
        root.sessionId = id;
        root.sessionTitle = "";
        root.sessionOwned = false;
        root.pendingQuestion = "";
        root.messages = [];
        root.allMessages = [];
        root.visibleHistory = 8;
        root.historyBefore = 0;
        root.historyTotal = 0;
        root.loadingOlder = false;
        root.contextTokens = 0;
        root.contextWindow = 0;
        root.error = "";
        root.phase = "idle";
        root.stopTurnTimers();
        if (root.started)
            process.write(JSON.stringify({ cmd: "load", sessionId: id }) + "\n");
    }

    function selectModel(id: string): void {
        if (!root.streaming)
            root.selectedModel = id;
    }

    function refreshSessions(): void {
        if (root.started)
            process.write(JSON.stringify({ cmd: "list" }) + "\n");
    }

    function refreshAgents(): void {
        if (root.started) {
            const parent = root.defaultSessionId || root.sessionId;
            if (parent.length > 0)
                process.write(JSON.stringify({ cmd: "subagents", parent }) + "\n");
        }
    }

    function handleSubagents(agents: var): void {
        // Keep the open conversation even when its agent stops being live.
        // The tab/session remains readable; switching away is the user's choice.
        root.agentSessions = agents || [];
    }

    function viewAgent(id: string): void {
        if (!id || root.streaming)
            return;
        root.viewingAgent = true;
        root.selectSession(id, true);
    }

    function viewHome(): void {
        if (!root.defaultSessionId)
            return;
        if (root.streaming)
            root.cancel();
        root.viewingAgent = false;
        root.selectSession(root.defaultSessionId, false);
    }

    function reloadCurrent(): void {
        if (root.started && root.sessionId.length > 0)
            process.write(JSON.stringify({ cmd: "load", sessionId: root.sessionId }) + "\n");
    }

    function attachFile(): void {
        // Attachments are intentionally not part of v1.
    }

    function start(): void {
        if (root.started)
            return;
        root.stopping = false;
        root.started = true;
        root.phase = "reconnecting";
    }

    function stop(): void {
        if (!root.started || root.streaming)
            return;
        root.stopping = true;
        root.started = false;
        root.ready = false;
        root.phase = "idle";
        root.stopTurnTimers();
    }

    Timer {
        id: firstReplyTimer

        interval: root.firstReplyTimeout
        repeat: false
        onTriggered: root.failSlowTurn(Tr.tr("The agent did not start answering in time."))
    }

    Timer {
        id: turnTimer

        interval: root.turnTimeout
        repeat: false
        onTriggered: root.failSlowTurn(Tr.tr("The agent took too long to answer. The turn was cancelled."))
    }

    Timer {
        id: reconnectTimer

        interval: 1000
        repeat: false
        onTriggered: {
            if (!root.started)
                root.started = true;
        }
    }

    Connections {
        function onSpeakRepliesChanged(): void {
            if (!AssistantSettings.speakReplies)
                Quickshell.execDetached(["padilha-voice", "stop"]);
        }

        target: AssistantSettings
    }

    Process {
        id: process

        command: [root.backendBinary, "--stdio"]
        running: root.started
        stdinEnabled: true

        stdout: SplitParser {
            onRead: line => root.handle(line)
        }

        stderr: SplitParser {
            onRead: line => {
                if (line.trim().length > 0)
                    console.warn("padilha-dsh:", line);
            }
        }

        onExited: {
            root.ready = false;
            root.streaming = false;
            root.started = false;
            root.activeId = -1;
            root.stopTurnTimers();
            if (root.stopping) {
                root.stopping = false;
                root.phase = "idle";
                return;
            }
            root.scheduleReconnect();
        }
    }
}
