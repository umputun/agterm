#pragma once

#include <QHash>
#include <QJsonArray>
#include <QJsonObject>
#include <QList>
#include <QObject>
#include <QSet>
#include <QString>
#include <QStringList>

#include <optional>

class QTimer;

// A sidebar row colour, a Store::tintPalette name or a lowercase #rrggbb: its icon, its name, and a workspace's band or a
// session's wash; empty = none.
struct Tint {
    QString color;
    bool operator==(const Tint &) const = default;
};

// One ElisCore TintColor with its macOS system colour per appearance, as #rrggbb.
struct TintSwatch {
    QString name, light, dark;
};

// One styled run of a session's sidebar second line: the spans array ElisBridge produces, color one of ElisCore's
// TintColor names ("" = the row's own colour).
struct InfoSpan {
    QString text;
    bool bold = false, italic = false, code = false, dim = false;
    QString color;
    bool operator==(const InfoSpan &) const = default;
};

struct Session {
    QString id;
    QString name; // pinned by a rename; empty = derived from the cwd
    QString cwd;
    QString status = QStringLiteral("idle"); // idle | active | completed | blocked; never persisted
    bool blink = false;
    bool autoReset = false; // a completed status clears once the session is viewed
    bool flagged = false;
    QString title;   // last title a program running in the session set (or its command's name), spinner glyphs stripped
    QString agent;   // launcher id of the coding agent in the foreground, "" for none; not persisted
    QString agentPane; // left | right: the pane `agent` runs in, "" with none; not persisted
    QString agentSessionId; // Claude Code's conversation id seen in the agent's pane; outlives claude, not persisted
    // pane id -> the absolute cwd its agent reports with session.status --cwd (it follows EnterWorktree, the shell's
    // does not), while that pane's sample shows an agent; the CI line and file panel read it, not persisted
    QHash<QString, QString> agentCwd;
    // each pane (left | right) the sampler sees codex in, with what its title last said: ElisCore's CodexTitlePane;
    // not persisted
    struct CodexTitle {
        QString state; // working | blocked | ready, "" before the pane's first submitted prompt
        bool armed = false, hooksReport = false;
    };
    QHash<QString, CodexTitle> codexTitle;
    QString codexStatusPane; // the pane whose title set the status shown, "" once anything else sets it
    bool busy = false; // a program other than the shell holds the main pane's foreground; not persisted
    QString command; // run instead of a shell at creation, not persisted
    QString splitCwd, splitCommand; // the same for the split pane's first spawn, not persisted
    // one session, up to two terminals: the split pane is a second shell sharing the sidebar row
    bool hasSplit = false;
    bool splitVisible = false;
    QString splitAxis = QStringLiteral("vertical"); // vertical = side by side, horizontal = top and bottom
    double splitRatio = 0.5;
    double fontSize = 0, splitFontSize = 0; // points each pane was zoomed to; 0 = the profile's
    int unseen = 0;              // notifications raised while the session was not in front of you
    QString parentId;            // a companion is pinned to its parent, listed right after it
    Tint tint;
    QString context; // a short line of what the session is about, set from outside (session.context)
    QList<InfoSpan> infoSpans; // the sidebar's second line under the name: the CI line; runtime only, empty = none
    QJsonObject ci;            // the GitHub CI that line shows, the tree's `ci`; runtime only, empty = none
    // re-run restore: argv captured at quit (persisted), its one-shot replay this launch (not persisted), and a pinned
    // command that beats both (persisted; "" = pinned to nothing)
    QStringList foreground, splitForeground, replay, splitReplay;
    std::optional<QString> restorePin, splitRestorePin;
    // the line that resumes the agent conversation it ran last (claude --resume <id>), not persisted; a closed
    // session keeps it, and its reopened shell types it
    QString resume;
    // each pane's identity (a UUID): its ELIS_PANE_ID and the name of its live zmx daemon; persisted, and a pane that
    // starts over (a split opened again, a parent's respawn) gets a new one
    QString paneId, splitPaneId;
    // the row's progress fill, runtime only: session.progress's, else OSC 9;4's with the elisPaneId of the pane that sent it
    QJsonObject controlProgress, terminalProgress;
    QString terminalProgressPane;
    // a page row's page as the Mac's PageSnapshot JSON (file or url, its flags); empty for a terminal. A page row runs
    // no shell and has no pane identity. pageIdentity is what its strip names (file or origin), runtime only.
    QJsonObject page;
    QString pageIdentity;

    QString displayName() const;
};

struct Workspace {
    QString id;
    QString name;
    QString folder; // last directory one of its sessions reported; where new sessions open
    QList<Session> sessions;
    Tint tint; // colours the workspace row and the band around its open sessions, and washes its terminals
    QString projectFolder;
};

struct Settings {
    QString newSessionDirectory = QStringLiteral("workspace"); // home | workspace | custom
    QString newSessionCustomDirectory;
    QString newSessionPlacement = QStringLiteral("end"); // end | afterCurrent
    QString statusReset = QStringLiteral("firstKey");    // firstKey | enter | never
    QString lastLauncher = QStringLiteral("terminal");
    bool confirmCloseSession = false;
    bool closeUndo = true; // GUI closes keep a short undo grace
    bool workspaceRowClickExpands = true;
    bool preventSleepWhileActive = true; // no automatic suspend while an agent's status is active
    // Appearance; empty / 0 = the Konsole profile's own
    QString fontFamily, theme;
    double fontSize = 0;
    QString cursorStyle; // block | bar | underline
    QString cursorBlink; // blink | steady
    double sidebarFontSize = 0, interfaceFontSize = 0;
    double windowTransparency = 0;          // percent see-through of the window and terminal backgrounds; 0 = opaque
    double htmlOverlayZoom = 0;             // the one page zoom every page overlay shows at; 0 = actual size
    bool windowBlur = false;                // KWin blurs what shows through
    // Interface: master's InterfaceElement raw names; workspaceName and customCommands are off until shown
    QStringList hiddenInterfaceElements, shownInterfaceElements;
    bool shows(const QString &element) const;
    // Notifications
    bool notificationsEnabled = true, notificationBadgeEnabled = true;
    QString notificationSoundName;               // a freedesktop sound-theme name; "" = none
    QString dockBounce = QStringLiteral("off");   // the taskbar entry asks for attention: off | once | untilFocused
    // Agent Status; "" = elis's default colour / circle
    QString activeStatusColorHex, blockedStatusColorHex, completedStatusColorHex;
    QString activeStatusShape, blockedStatusShape, completedStatusShape; // circle square triangle diamond capsule star
    QString blockedStatusSoundName;
    bool attentionIncludesActive = false;
    QString autoFollowAttention = QStringLiteral("off"); // off s5 s10 s30 s60 m5: idle time before the window follows a blocked session
    bool autoFollowStayOnActive = false;                  // hold the selection while the current session is active
    QString flaggedViewLayout = QStringLiteral("flat");   // flat (session : workspace) | plain | tree
    QString sidebarDensity = QStringLiteral("default");   // default | compact
    QString sessionInfoDisplay = QStringLiteral("always"); // where the sidebar draws a session's second line: always | flagged | off
    // Key Mapping: the directory holding keymap.conf and hooks.conf; "" = the default
    QString configDirectory;
    QString restoreMode = QStringLiteral("live"); // none | rerun | live; takes effect at the next launch
    QString linkOpenMode; // where a clicked web link opens: "" (browser) | overlay | overlay95 | overlay75 | overlay50

    QJsonObject toJson() const;
    static Settings fromJson(const QJsonObject &o);
};

// The workspace -> session tree. Owns no terminals: the window reacts to its signals.
class Store : public QObject
{
    Q_OBJECT
public:
    enum class Key { Plain, Submit, Interrupt };
    static const QStringList statuses;
    static const QList<TintSwatch> &tintPalette(); // ElisCore's, in menu order
    static const QJsonArray &tintShownParts();     // the tree's tintOn
    // A tint request by ElisCore's parse: cmd session.tint/workspace.tint, else a new's optional tint. Sets *tint to the
    // normalized colour ("" = none) and returns "", or returns the refusal.
    static QString parseTint(const QString &cmd, const QJsonObject &args, QString *tint);
    static QJsonObject bridge(char *(*call)(const char *), const QJsonObject &request); // an ElisBridge JSON call
    static QJsonObject bridgeText(char *(*call)(const char *), const QString &text); // one taking raw text; empty for a null reply

    QList<Workspace> workspaces;
    QString selected;
    QStringList recent; // session ids, most recently selected first
    struct Closed {
        QString workspaceId, name, cwd;
        int index;
        QString id;          // the closed session's id, which recent.open accepts
        qint64 closedAt = 0; // ms since the epoch
        QString title;       // its display name at close
        QString resume;      // Session::resume, typed into the reopened shell
        QJsonObject page;    // Session::page: a page row reopens as its page
    };
    QList<Closed> closed; // most recent first; Reopen Closed Item brings the shell back where it was
    // a close inside its undo grace: the sessions are out of the tree, their terminals still running
    struct Parked {
        QString workspaceId;
        int index;
        Session session;
    };
    struct PendingClose {
        int serial = 0;
        QList<Parked> sessions;
        Workspace workspace; // a whole workspace close; id empty otherwise
        int workspaceIndex = -1;
        bool focusMember = false;
        QString select;
    };
    QList<PendingClose> pending; // newest last
    int graceMs = 3000;
    int progressExpiryMs = 15000; // a terminal progress with no update since; a killed program never sends its clear
    Settings settings;
    QString restoreModeAtLaunch = QStringLiteral("live"); // frozen by the first fromJson
    // the line to type into a pane's new shell: the pin, else the capture if restorable; consumed once
    QString takeReplay(const QString &id, bool split, const QStringList &denylist);
    bool flaggedView = false; // the sidebar shows flagged sessions only; navigation follows it
    QSet<QString> collapsed;  // folded workspace rows and companion parents, shared by the tree and the flagged tree
    // the workspace filter: a marked set, applied or suspended; never applied while empty
    QStringList focused;
    bool focusEnabled = false;
    QString freshWorkspace; // an empty workspace just created or selected; active until a session is selected

    Session *session(const QString &id);
    Workspace *workspace(const QString &id);
    Workspace *workspaceOf(const QString &sessionId);
    QList<Session *> allSessions();
    QList<Workspace *> visibleWorkspaces();  // the marked set while the filter applies, else all
    QList<Session *> navigableSessions();    // flagged ones in the flagged view, else those of visible workspaces
    QStringList recentOthers(int limit = 15); // the MRU sessions on screen, the current one excluded
    bool isSoleFocus(const QString &workspaceId) const { return focusEnabled && focused == QStringList{workspaceId}; }

    // target: "" or "active" -> current; else exact id, unique id prefix, or unique exact name.
    QString resolveSession(const QString &target, QString *error);
    QString resolveWorkspace(const QString &target, QString *error);
    QString workspaceOwning(const QString &folder) const;
    QString workspaceRemembering(const QString &folder) const;
    QString newSessionCwd(const QString &workspaceId, const QString &currentCwd) const;

    QString addWorkspace(const QString &name, bool collapsed = false, const QString &projectFolder = {}, bool reveal = false);
    // index -1 follows settings.newSessionPlacement
    QString addSession(const QString &workspaceId, const QString &name, const QString &cwd, const QString &command = {}, int index = -1,
                       const QString &resume = {}, const QString &id = {}, // id: a reopened session keeps its own
                       const QJsonObject &page = {});
    // a page row showing `page` (Session::page): a companion of anchorId, or a top-level row right after its group
    QString addPageRow(const QString &anchorId, bool companion, const QJsonObject &page, const QString &cwd);
    QString duplicateSession(const QString &id, const QString &cwd);
    // a companion of `parentId` (a companion target means its parent), after the parent's last companion
    QString addCompanion(const QString &parentId, const QString &name, const QString &cwd, const QString &command = {});
    QStringList companionsOf(const QString &parentId) const;
    void removeSession(const QString &id);
    QString reopenClosed(const QString &closedId = {}); // "" when nothing (or no such item) was closed
    bool softClose(const QStringList &ids); // closes with the undo grace; finalized by a timer
    bool softRemoveWorkspace(const QString &id);
    bool undoClose();                       // the newest pending close back in place, shells intact
    void finalizePending(int serial = -1);  // -1: every pending close, as at quit
    void removeWorkspace(const QString &id);
    void renameSession(const QString &id, const QString &name); // "" reverts to the cwd-derived name
    void renameWorkspace(const QString &id, const QString &name);
    bool moveSession(const QString &id, const QString &workspaceId, int index); // index -1 = end
    // session.move, as AppStore's: index counts the target without the moving rows, -1 appends; returns the rows moved
    int moveSessions(const QStringList &ids, const QString &workspaceId, int index);
    // where --after/--before anchorId lands ids; false when that changes nothing
    bool placement(const QStringList &ids, const QString &anchorId, bool after, QString *workspaceId, int *index);
    void reorderSession(const QString &id, const QString &direction); // up | down | top | bottom
    bool moveWorkspace(const QString &id, int index);
    bool reorderWorkspace(const QString &id, const QString &direction);
    bool selectWorkspace(const QString &id);
    void select(const QString &id);
    // what selecting clears, without moving the selection (session.seen): the badge and an auto-reset completed status
    void markVisited(const QString &id);
    // ifIdle: applies only while the row is idle, else an ok no-op that leaves status and flags untouched (master's --if-idle)
    bool setStatus(const QString &id, const QString &status, bool autoReset = false, bool blink = false, bool ifIdle = false);
    void setFlag(const QString &id, bool flagged);
    bool focusWorkspace(const QString &id, const QString &mode); // on | off | toggle | add; false on another mode
    void setFilter(bool on);
    // id names a session or a workspace; color "" clears
    void setTint(const QString &id, const QString &color);
    void setCwd(const QString &id, const QString &cwd);
    void setTitle(const QString &id, const QString &title);
    void setAgent(const QString &id, const QString &agent, const QString &pane = QStringLiteral("left"));
    void setAgentSessionId(const QString &id, const QString &claudeId);
    // the panes (left | right) codex runs in; one it left ends the turn or prompt its title still reported
    void setCodexPanes(const QString &id, const QStringList &panes);
    // a codex pane's title reports its status until a session.status write from that pane hands it to the hooks
    void applyTerminalTitle(const QString &id, const QString &pane, const QString &title);
    void noteStatusWriter(const QString &id, const QString &pane);
    void setBusy(const QString &id, bool busy);
    void setCi(const QString &id, const QJsonObject &ci, const QList<InfoSpan> &spans);
    void setControlProgress(const QString &id, const std::optional<QJsonObject> &progress); // nullopt clears
    // update is elis_progress_terminal's {"update":"set","progress"} or {"update":"clear"}; a clear from another pane is ignored
    void setTerminalProgress(const QString &id, const QString &pane, const QJsonObject &update);
    void clearTerminalProgress(const QString &id, const QString &pane) { setTerminalProgress(id, pane, {{"update", "clear"}}); }
    // what the row fills, control before terminal: {"value","fraction"?,"source"}, empty for none
    static QJsonObject progressNode(const Session &s);
    void setSettings(const Settings &s);
    void keyPressed(const QString &id, Key key);
    // ⌘D / ⌘⇧D: create, transpose (other axis), or hide (same axis)
    void toggleSplit(const QString &id, const QString &axis);
    void setSplit(const QString &id, bool hasSplit, bool visible, const QString &axis);
    void requestSwap(const QString &id) { Q_EMIT swapRequested(id); }
    void notify(const QString &id, const QString &title, const QString &body) { Q_EMIT notified(id, title, body); }
    void setUnseen(const QString &id, int count);
    QString go(const QString &direction, QString *error); // next | prev | first | last | next-attention | prev-attention (and previous…)

    QJsonObject toJson() const;
    void fromJson(const QJsonObject &o);

    static QString stripTitleSpinner(const QString &title);

Q_SIGNALS:
    void changed();
    void sessionAdded(const QString &id);
    void sessionRemoved(const QString &id);
    void selectionChanged(const QString &id);
    void statusChanged(const QString &id, const QString &status);
    void progressChanged(const QString &id); // what the row shows changed
    void titleChanged(const QString &id);
    void paneLayoutChanged(const QString &id);
    void swapRequested(const QString &id);
    void notified(const QString &id, const QString &title, const QString &body);
    void settingsChanged();

private:
    static QString newId();
    QString goTo(const QString &direction, QString *error);
    Tint *tintOf(const QString &id);
    int indexIn(const Workspace &w, const QString &sessionId) const;
    QList<QStringList> sessionOrder() const;
    void relocate(const QStringList &block, const QString &workspaceId, const QString &before);
    bool moveCompanions(const QStringList &ids, int index);
    void commitFocus(QStringList ids, bool enabled);
    void reselect(const Workspace *w, int i); // after the selected session left w at row i; w null when w went too
    bool park(const PendingClose &close);
    template<typename F> void changeProgress(Session *s, F change);
    QHash<QString, QTimer *> m_progressExpiry;
    int m_pendingSerial = 0;
    bool m_loaded = false;
};
