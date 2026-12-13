#include "assistant.h"
#include "ci.h"
#include "control.h"
#include "elis_bridge.h"
#include "hooks.h"
#include "installers.h"
#include "keymap.h"
#include "launcher.h"
#include "restore.h"
#include "store.h"
#include "transcript.h"
#include "zmx.h"

#include <QDir>
#include <QFileInfo>
#include <QJsonArray>
#include <QJsonDocument>
#include <QProcess>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QSignalSpy>
#include <QSqlDatabase>
#include <QSqlQuery>
#include <QTest>
#include <QThread>
#include <QUuid>
#include <csignal>
#include <future>

class FakeTerminals : public Terminals
{
public:
    QString typed, typedPane;
    QStringList typedTo;
    QString refuseType; // the session whose typing fails
    QString screen = QStringLiteral("a\nb\nc\n\n");
    bool type(const QString &id, const QString &pane, const QString &text, QString *error) override
    {
        if (id == refuseType)
            return *error = QStringLiteral("pane gone"), false;
        return typed += text, typedPane = pane, typedTo << id, true;
    }
    QString scrollback = QStringLiteral("old\na\nb\nc\n  \n");
    QString lastPane;
    QString text(const QString &, const QString &pane, bool history, QString *) override { return lastPane = pane, history ? scrollback : screen; }
    QHash<QString, QStringList> panes; // session -> pane ids
    QStringList paneIds(const QString &id) const override { return panes.value(id); }
    QHash<QString, Backing> backings; // "<session>:<pane>"
    Backing backing(const QString &id, const QString &pane) const override { return backings.value(id + ':' + pane, Backing::None); }
    QList<QJsonObject> events;
    void emitEvent(const QString &kind, const QString &id, const QJsonObject &payload) override { events << QJsonObject{{"kind", kind}, {"session", id}, {"payload", payload}}; }
    QJsonObject info(const QString &) override { return {{"pid", 42}}; }
    QString appCmd;
    QJsonObject appArgs;
    bool appCommand(const QString &cmd, const QString &, const QJsonObject &args, QJsonObject *, QString *) override
    {
        appCmd = cmd;
        appArgs = args;
        return true;
    }
    QJsonObject sessionExtras(const QString &) const override { return {{"overlay", true}}; }
    QHash<QString, QStringList> argv; // pane -> foreground argv
    QStringList foregroundArgv(const QString &, const QString &pane) override { return argv.value(pane); }
    QString refuse; // the pane panePlan refuses
    bool panePlan(const QString &, const QString &pane, PanePlan *out, QString *error) override
    {
        if (pane == refuse)
            return *error = pane + " refused", false;
        *out = {QDir::tempPath(), pane == "right" ? "exec 'top'" : ""};
        return true;
    }
};

class FakeSink : public AssistantSink
{
public:
    QStringList inputs, providers;
    void enqueue(const QString &streamText) override { inputs << streamText; }
    void providerChanged(const QString &provider) override { providers << provider; }
    int clears = 0;
    void cleared() override { ++clears; }
};

// ControlDispatcherTranscriptTests' fixture: a Claude directory holding projects/-proj/c1.jsonl and a session running
// claude on it in its left pane
struct TranscriptFixture {
    QTemporaryDir root;
    Store s;
    FakeTerminals t;
    QString id;

    explicit TranscriptFixture(const QStringList &prompts = {QStringLiteral("hello")})
    {
        qputenv("CLAUDE_CONFIG_DIR", root.path().toUtf8());
        write(QStringLiteral("projects/-proj/c1.jsonl"), prompts, QStringLiteral("u"));
        id = dispatch(s, t, {{"cmd", "session.new"}}).value("result").toObject().value("id").toString();
        s.setAgent(id, QStringLiteral("claude"));
        s.setAgentSessionId(id, QStringLiteral("c1"));
    }
    ~TranscriptFixture() { qunsetenv("CLAUDE_CONFIG_DIR"); }
    QString path() const { return root.filePath(QStringLiteral("projects/-proj/c1.jsonl")); }
    // one user record per prompt, uuids <uuid>1, <uuid>2, ..., each the parent of the next
    void write(const QString &relative, const QStringList &prompts, const QString &uuid)
    {
        QDir(root.path()).mkpath(QFileInfo(root.filePath(relative)).path());
        QFile f(root.filePath(relative));
        QVERIFY(f.open(QIODevice::WriteOnly));
        for (int i = 0; i < prompts.size(); ++i)
            f.write(("{\"type\":\"user\",\"uuid\":\"" + uuid + QString::number(i + 1) + "\",\"parentUuid\":"
                     + (i ? "\"" + uuid + QString::number(i) + "\"" : QStringLiteral("null")) + ",\"isSidechain\":false,"
                     "\"timestamp\":\"T\",\"message\":{\"role\":\"user\",\"content\":\"" + prompts[i] + "\"}}\n").toUtf8());
    }
    // a deferred read runs on a worker, as the control server runs it: ElisCore traps on the main thread
    const QJsonObject read(const QJsonObject &args = {})
    {
        const QJsonObject r = dispatch(s, t, {{"cmd", "session.transcript"}, {"target", id}, {"args", args}});
        const std::function<QJsonObject()> job = takeDeferred();
        return r.value("deferred").toBool() && job ? std::async(std::launch::async, job).get() : r;
    }
    QString error(const QJsonObject &args) { return read(args).value("error").toString(); }
};

// a zmx client on a pty, as Konsole runs it
static void startClient(QProcess &p, const QMap<QString, QString> &set, const QStringList &argv)
{
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    for (const QString &k : env.keys())
        if (k.startsWith(QLatin1String("ELIS_")) || k.startsWith(QLatin1String("ZMX_")))
            env.remove(k);
    for (auto it = set.begin(); it != set.end(); ++it)
        env.insert(it.key(), it.value());
    p.setProcessEnvironment(env);
    p.start(QStringLiteral("script"), {QStringLiteral("-qfec"), Restore::shellQuoted(argv), QStringLiteral("/dev/null")});
}
static int clients(const QString &state, const QString &daemon)
{
    for (const Zmx::Record &r : Zmx::list(state).value_or(QList<Zmx::Record>()))
        if (r.name == daemon)
            return r.clients;
    return -1; // not listed
}
// every daemon a test starts lives in its own namespace, killed by its pane ids and removed with it
struct ZmxNamespace {
    QTemporaryDir state;
    QStringList panes;
    QString dir;
    QString pane()
    {
        panes << QUuid::createUuid().toString(QUuid::WithoutBraces);
        return panes.last();
    }
    ~ZmxNamespace()
    {
        Zmx::kill(state.path(), panes);
        if (!dir.isEmpty())
            QDir(dir).removeRecursively();
    }
};
static QString createDetached(ZmxNamespace &ns, const QString &pane, const QString &command)
{
    Zmx::Attach a = Zmx::attach(ns.state.path(), pane, QStringLiteral("/bin/sh"), {}, command, false);
    ns.dir = a.set.value("ZMX_DIR");
    a.argv.insert(2, QStringLiteral("--detached"));
    QProcess p;
    startClient(p, a.set, a.argv);
    p.waitForFinished(5000);
    return a.daemon;
}

class TestCore : public QObject
{
    Q_OBJECT

    const QJsonObject call(Store &s, FakeTerminals &t, const QString &cmd, const QString &target = {}, const QJsonObject &args = {})
    {
        return dispatch(s, t, {{"cmd", cmd}, {"target", target}, {"args", args}});
    }
    static QList<Assistant::Window> one(Store &s, FakeTerminals &t) { return {Assistant::Window{"w1", &s, &t}}; }

private Q_SLOTS:

    void configDirectoryFollowsSettingThenStateDirThenHome()
    {
        QCOMPARE(configDirectory("/x", "/state", "/home/u"), QStringLiteral("/x"));
        QCOMPARE(configDirectory({}, "/state", "/home/u"), QStringLiteral("/state/config"));
        QCOMPARE(configDirectory({}, {}, "/home/u"), QStringLiteral("/home/u/.config/elis"));
    }

    void chordsMapMacWordsByTheReadmeTable()
    {
        QString e;
        QCOMPARE(parseChordToken("cmd+o", &e), QStringList{"Ctrl+Shift+O"});
        QCOMPARE(parseChordToken("cmd+shift+d", &e), QStringList{"Ctrl+Alt+Shift+D"});
        QCOMPARE(parseChordToken("cmd+opt+up", &e), QStringList{"Ctrl+Alt+Shift+Up"});
        QCOMPARE(parseChordToken("ctrl+opt+down", &e), QStringList{"Ctrl+Alt+Down"});
        QCOMPARE(parseChordToken("ctrl+shift+/", &e), QStringList{"Ctrl+Shift+?"});
        QCOMPARE(parseChordToken("ctrl+a>g|f5", &e), (QStringList{"Ctrl+A, G", "F5"}));
        QVERIFY(parseChordToken("g", &e).isEmpty() && e.contains("modifier"));
        QVERIFY(parseChordToken("ctrl+bogus", &e).isEmpty() && e.contains("invalid chord"));
    }

    void keymapRebindsCollidesAndDiagnoses()
    {
        const QMap<QString, QStringList> defaults{{"new_session", {"Shift+Ctrl+N"}}, {"toggle_split", {"Ctrl+Shift+D"}}, {"select_theme", {}}};
        const Keymap km = parseKeymap(QStringLiteral("# comment\n"
                                                     "map ctrl+alt+l toggle_split\n"
                                                     "map ctrl+shift+n select_theme   # taken by new_session\n"
                                                     "map ctrl+alt+j toggle_scratch\n"
                                                     "map ctrl+alt+k bogus\n"
                                                     "command \"Edit\" ctrl+a>e --error-hud --error-position top kate \"$AGT_SESSION_PWD\" # c\n"
                                                     "command \"Plain\" [ -f x ] && echo y\n"
                                                     "command \"Edit\" ctrl+alt+e true\n"
                                                     "command \"Clash\" ctrl+alt+l true\n"
                                                     "command \"Bad\" --error-pane left true\n"
                                                     "global-hotkey ctrl+space\n"
                                                     "frobnicate\n"),
                                      defaults);
        QCOMPARE(km.bindings.value("toggle_split"), QStringList{"Ctrl+Alt+L"}); // the default is gone
        QCOMPARE(km.bindings.value("new_session"), QStringList{"Ctrl+Shift+N"});
        QVERIFY(km.bindings.value("select_theme").isEmpty());
        QCOMPARE(km.raw.value("toggle_split"), QStringLiteral("ctrl+alt+l"));
        QCOMPARE(km.commands.size(), 3);
        QCOMPARE(km.commands[0].keys, QStringList{"Ctrl+A, E"});
        QVERIFY(km.commands[0].errorHud);
        QCOMPARE(km.commands[0].errorPosition, QStringLiteral("top-center"));
        QCOMPARE(km.commands[0].command, QStringLiteral("kate \"$AGT_SESSION_PWD\""));
        QVERIFY(km.commands[1].keys.isEmpty());
        QCOMPARE(km.commands[1].command, QStringLiteral("[ -f x ] && echo y"));
        QVERIFY(km.commands[2].keys.isEmpty()); // collided with toggle_split's new chord
        QStringList messages;
        for (const auto &d : km.diagnostics)
            messages << QString::number(d.line) + ":" + d.message;
        const QString all = messages.join('\n');
        QVERIFY2(all.contains("3:chord 'Ctrl+Shift+N' conflicts with built-in 'new_session'"), qPrintable(all));
        QVERIFY2(all.contains("4:action 'toggle_scratch' is not available in Elis"), qPrintable(all));
        QVERIFY2(all.contains("5:unknown action 'bogus'"), qPrintable(all));
        QVERIFY2(all.contains("8:command 'Edit' is already defined"), qPrintable(all));
        QVERIFY2(all.contains("9:custom command 'Clash' shortcut 'Ctrl+Alt+L' conflicts with built-in 'toggle_split'"), qPrintable(all));
        QVERIFY2(all.contains("10:command 'Bad' requires --error-hud"), qPrintable(all));
        QVERIFY2(all.contains("11:global-hotkey"), qPrintable(all));
        QVERIFY2(all.contains("12:unknown verb 'frobnicate'"), qPrintable(all));
        // a starter written from the defaults parses clean and changes nothing
        const Keymap starter = parseKeymap(starterKeymap(defaults), defaults);
        QVERIFY(starter.diagnostics.isEmpty());
        QCOMPARE(starter.bindings.value("new_session"), QStringList{"Ctrl+Shift+N"});
    }

    void tokensExpandRaw()
    {
        QCOMPARE(expandTokens("open {AGT_SESSION_PWD} {AGT_NOPE} {AGT_PANE}", {{"AGT_SESSION_PWD", "/tmp"}}), QStringLiteral("open /tmp {AGT_NOPE} "));
    }

    void hooksParseKindsAndDuplicates()
    {
        QList<KeymapDiagnostic> d;
        const auto hooks = parseHooks("on status echo # kept verbatim\non bogus x\non notify\nmap x y\non status echo # kept verbatim\non tree.changed true\n", &d);
        QCOMPARE(hooks.size(), 2);
        QCOMPARE(hooks[0].command, QStringLiteral("echo # kept verbatim"));
        QCOMPARE(hooks[1].line, 6);
        QCOMPARE(d.size(), 4);
        QVERIFY(d[0].message.contains("unknown event kind 'bogus'"));
        QVERIFY(d[1].message.contains("no shell line"));
        QVERIFY(d[2].message.contains("unknown verb 'map'"));
        QVERIFY(d[3].message.contains("already defined"));
        QList<KeymapDiagnostic> none;
        QVERIFY(parseHooks(starterHooks(), &none).isEmpty() && none.isEmpty());
        QCOMPARE(parseHooks("on phone.attached a\non phone.detached b\non phone.claimed c\non phone.released d\non phone.connected e\n"
                            "on phone.disconnected f\non phone.refused g\n", &none).size(), 7);
        QVERIFY(none.isEmpty() && EventSource::kinds.contains("phone.claimed"));
    }

    void hooksRunWithTheEventOnStdinAndReportFailures()
    {
        QTemporaryDir dir;
        const QString out = dir.filePath("out");
        QFile conf(dir.filePath("hooks.conf"));
        QVERIFY(conf.open(QIODevice::WriteOnly));
        conf.write(QStringLiteral("on status cat >> '%1'; echo \"$AGT_EVENT_STATUS $AGT_SESSION_ID $AGT_SOCKET\" >> '%1'\non status exit 3\n").arg(out).toUtf8());
        conf.close();
        Store s;
        EventSource events(s);
        HookRunner hooks;
        hooks.socket = "/tmp/sock";
        QSignalSpy failed(&hooks, &HookRunner::failed);
        QCOMPARE(hooks.load(conf.fileName()), 0);
        connect(&events, &EventSource::event, &hooks, &HookRunner::fire);
        const QString id = s.addSession(s.addWorkspace("w"), {}, {});
        s.setStatus(id, "blocked");
        s.setStatus(id, "completed");
        QTRY_COMPARE(failed.size(), 1); // one banner until the hook next succeeds
        QTRY_VERIFY(QFile(out).size() > 0 && QFile::exists(out));
        QTRY_VERIFY([&] {
            QFile f(out);
            return f.open(QIODevice::ReadOnly) && f.readAll().count('\n') == 4;
        }());
        QFile f(out);
        QVERIFY(f.open(QIODevice::ReadOnly));
        const QList<QByteArray> lines = f.readAll().split('\n');
        const QJsonObject e = QJsonDocument::fromJson(lines[0]).object();
        QCOMPARE(e["kind"].toString(), QStringLiteral("status"));
        QCOMPARE(e["session"].toString(), id);
        QCOMPARE(e["payload"]["previous"].toString(), QStringLiteral("idle"));
        QCOMPARE(lines[1], QByteArray("blocked ") + id.toUtf8() + " /tmp/sock");
        QCOMPARE(QJsonDocument::fromJson(lines[2]).object()["payload"].toObject()["previous"].toString(), QStringLiteral("blocked"));
        QTRY_VERIFY(hooks.list()["hooks"].toArray()[1].toObject()["lastFailure"].toString().contains("exit status 3"));
        QCOMPARE(failed.size(), 1);
    }

    void settingsRoundTripByMasterNames()
    {
        Settings a;
        a.theme = "DarkPastels";
        a.fontSize = 13;
        a.notificationsEnabled = false;
        a.preventSleepWhileActive = false;
        a.hiddenInterfaceElements = {"split"};
        a.shownInterfaceElements = {"workspaceName"};
        const QJsonObject o = a.toJson();
        QCOMPARE(o["theme"].toString(), QStringLiteral("DarkPastels"));
        const Settings b = Settings::fromJson(o);
        QCOMPARE(b.theme, a.theme);
        QCOMPARE(b.fontSize, 13.0);
        QVERIFY(!b.notificationsEnabled && b.closeUndo && !b.preventSleepWhileActive);
        QVERIFY(!b.shows("split") && b.shows("sessionName") && b.shows("workspaceName") && !b.shows("customCommands"));
        QVERIFY(Settings::fromJson({}).closeUndo && Settings::fromJson({}).preventSleepWhileActive); // an old file keeps the defaults
    }
    void sessionNewCreatesDefaultWorkspaceAndSelects()
    {
        Store s;
        FakeTerminals t;
        QSignalSpy added(&s, &Store::sessionAdded);
        const auto r = call(s, t, "session.new", {}, {{"name", "api"}, {"cwd", QDir::tempPath()}});
        QVERIFY(r["ok"].toBool());
        QCOMPARE(added.count(), 1);
        QCOMPARE(s.workspaces.size(), 1);
        QCOMPARE(s.selected, r["result"]["id"].toString());
        QCOMPARE(s.session(s.selected)->cwd, QDir::tempPath());
    }

    void sessionNewRejectsMissingDirAndUnknownWorkspaceName()
    {
        Store s;
        FakeTerminals t;
        QVERIFY(!call(s, t, "session.new", {}, {{"cwd", "/definitely/not/here"}})["ok"].toBool());
        QVERIFY(!call(s, t, "session.new", {}, {{"workspaceName", "x"}})["ok"].toBool());
        QVERIFY(call(s, t, "session.new", {}, {{"workspaceName", "x"}, {"createWorkspace", true}})["ok"].toBool());
        QCOMPARE(s.workspaces.first().name, QStringLiteral("x"));
    }

    void targetsResolveByIdPrefixAndName()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "alpha", {});
        s.addSession(ws, "beta", {});
        QString err;
        QCOMPARE(s.resolveSession(a, &err), a);
        QCOMPARE(s.resolveSession(a.left(6), &err), a);
        QCOMPARE(s.resolveSession("alpha", &err), a);
        QVERIFY(s.resolveSession("gamma", &err).isEmpty());
        QVERIFY(err.contains("no session"));
        QVERIFY(s.resolveSession({}, &err).isEmpty()); // nothing selected yet
    }

    void closingSelectedSelectsNeighbour()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {}), c = s.addSession(ws, "c", {});
        s.select(b);
        s.removeSession(b);
        QCOMPARE(s.selected, c);
        s.removeSession(c);
        QCOMPARE(s.selected, a);
        s.removeSession(a);
        QVERIFY(s.selected.isEmpty());
    }

    void statusAndAttentionNavigation()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {}), c = s.addSession(ws, "c", {});
        s.select(a);
        QVERIFY(!call(s, t, "session.status", c, {{"status", "bogus"}})["ok"].toBool());
        QVERIFY(call(s, t, "session.status", c, {{"status", "blocked"}})["ok"].toBool());
        QString err;
        QCOMPARE(s.go("next-attention", &err), c);
        QCOMPARE(s.go("next", &err), a); // wraps
        QCOMPARE(s.go("prev", &err), c);
        s.keyPressed(c, Store::Key::Plain);
        QCOMPARE(s.session(c)->status, QStringLiteral("idle"));
        QCOMPARE(s.go("next-attention", &err), c); // nothing needs attention: the selection stays, as master
        QCOMPARE(s.go("previous", &err), b);
        QVERIFY(s.go("sideways", &err).isEmpty());
        Q_UNUSED(b);
    }

    void completedWithAutoResetClearsWhenViewed()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {});
        s.select(a);
        s.setStatus(b, "completed", true);
        s.select(b);
        QCOMPARE(s.session(b)->status, QStringLiteral("idle"));
        s.setStatus(b, "completed", true);
        s.select(b);
        QCOMPARE(s.session(b)->status, QStringLiteral("completed")); // a same-value selection changes nothing
        s.markVisited(b);
        QCOMPARE(s.session(b)->status, QStringLiteral("idle"));
        s.setStatus(b, "completed", true);
        s.select(a);
        QCOMPARE(s.session(b)->status, QStringLiteral("idle")); // the session left too
        s.setStatus(a, "completed");
        s.markVisited(a);
        QCOMPARE(s.session(a)->status, QStringLiteral("completed"));
        FakeTerminals t;
        s.setStatus(b, "completed", true);
        s.setUnseen(b, 2);
        QVERIFY(call(s, t, "session.seen", b, {})["ok"].toBool());
        QCOMPARE(s.session(b)->status, QStringLiteral("idle"));
        QCOMPARE(s.session(b)->unseen, 0);
    }

    void seenClearsAnAutoResetStatusWithoutSelecting()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {});
        s.select(a);
        s.setStatus(b, "completed", true);
        s.setUnseen(b, 2);
        QVERIFY(call(s, t, "session.seen", b)["ok"].toBool());
        QCOMPARE(s.session(b)->status, QStringLiteral("idle"));
        QCOMPARE(s.session(b)->unseen, 0);
        QCOMPARE(s.selected, a);
        s.setStatus(b, "completed");
        QVERIFY(call(s, t, "session.seen", b)["ok"].toBool());
        QCOMPARE(s.session(b)->status, QStringLiteral("completed"));
    }

    void statusIfIdleNeverOverwritesABusyRow()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {});
        s.select(a);
        QVERIFY(call(s, t, "session.status", b, {{"status", "active"}, {"ifIdle", true}})["ok"].toBool());
        QCOMPARE(s.session(b)->status, QStringLiteral("active")); // an idle row takes the write
        s.setStatus(b, "blocked");
        QVERIFY(call(s, t, "session.status", b, {{"status", "active"}, {"ifIdle", true}, {"blink", true}})["ok"].toBool());
        QCOMPARE(s.session(b)->status, QStringLiteral("blocked")); // a subagent must not erase the main agent's prompt
        QVERIFY(!s.session(b)->blink);
        s.setStatus(b, "completed", true);
        QVERIFY(call(s, t, "session.status", b, {{"status", "active"}, {"ifIdle", true}})["ok"].toBool());
        s.select(b);
        QCOMPARE(s.session(b)->status, QStringLiteral("idle")); // the skipped write kept --auto-reset
        QVERIFY(!call(s, t, "session.status", b, {{"status", "bogus"}, {"ifIdle", true}})["ok"].toBool());
    }

    void statusCwdLandsOnTheWritersPane()
    {
        Store s;
        FakeTerminals t;
        const QString a = s.addSession(s.addWorkspace("w"), "a", {});
        Session *x = s.session(a);
        x->paneId = "L", x->splitPaneId = "R", x->hasSplit = true;
        QVERIFY(call(s, t, "session.status", a, {{"status", "active"}, {"cwd", "/repo/.claude/worktrees/w"}})["ok"].toBool());
        QVERIFY(call(s, t, "session.status", a, {{"status", "active"}, {"pane", "right"}, {"cwd", "/r"}})["ok"].toBool());
        // a promoted survivor keeps its baked `right`; its pane id names the slot it holds now
        QVERIFY(call(s, t, "session.status", a, {{"status", "active"}, {"pane", "right"}, {"paneID", "L"}, {"cwd", "/l"}})["ok"].toBool());
        QCOMPARE(x->agentCwd, (QHash<QString, QString>{{"L", "/l"}, {"R", "/r"}}));
        QVERIFY(call(s, t, "session.status", a, {{"status", "active"}, {"ifIdle", true}, {"cwd", "/sub"}})["ok"].toBool());
        QVERIFY(call(s, t, "session.status", a, {{"status", "active"}, {"pane", "scratch"}, {"cwd", "/sub"}})["ok"].toBool());
        QCOMPARE(x->agentCwd.value("L"), QStringLiteral("/l"));
        const QJsonObject relative = call(s, t, "session.status", a, {{"status", "idle"}, {"cwd", "repo"}});
        QCOMPARE(relative["error"].toString(), QStringLiteral("cwd must be an absolute path"));
        QCOMPARE(x->status, QStringLiteral("active"));
    }

    void controlWinsOverTerminal()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), "a", {});
        QSignalSpy spy(&s, &Store::progressChanged);
        s.setTerminalProgress(a, "p1", {{"update", "set"}, {"progress", QJsonObject{{"percent", 40}}}});
        QCOMPARE(Store::progressNode(*s.session(a)), (QJsonObject{{"value", "40%"}, {"fraction", 0.4}, {"source", "terminal"}}));
        s.setControlProgress(a, QJsonObject{{"done", 3}, {"total", 7}});
        QCOMPARE(Store::progressNode(*s.session(a))["source"].toString(), QStringLiteral("control"));
        QCOMPARE(Store::progressNode(*s.session(a))["value"].toString(), QStringLiteral("3/7"));
        s.setTerminalProgress(a, "p1", {{"update", "set"}, {"progress", QJsonObject{{"percent", 60}}}});
        QCOMPARE(spy.size(), 2); // a terminal update under a control progress shows nothing new
        s.setControlProgress(a, std::nullopt);
        QCOMPARE(Store::progressNode(*s.session(a))["value"].toString(), QStringLiteral("60%"));
    }

    void completedEdgeClearsControlOnly()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), "a", {});
        s.setStatus(a, "active");
        s.setControlProgress(a, QJsonObject{{"percent", 40}});
        s.setTerminalProgress(a, "p1", {{"update", "set"}, {"progress", QJsonObject{{"indeterminate", true}}}});
        s.setStatus(a, "active", false, true);
        QVERIFY(!s.session(a)->controlProgress.isEmpty()); // a blink change is no status change
        s.setStatus(a, "completed");
        QVERIFY(s.session(a)->controlProgress.isEmpty());
        QCOMPARE(Store::progressNode(*s.session(a)), (QJsonObject{{"value", "indeterminate"}, {"source", "terminal"}}));
        s.setControlProgress(a, QJsonObject{{"percent", 40}});
        s.setStatus(a, "blocked");
        QVERIFY(!s.session(a)->controlProgress.isEmpty());
        s.setStatus(a, "idle");
        QVERIFY(s.session(a)->controlProgress.isEmpty());
    }

    void terminalClearFromTheOtherPaneIsIgnored()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), "a", {});
        s.setTerminalProgress(a, "left", {{"update", "set"}, {"progress", QJsonObject{{"percent", 40}}}});
        s.setTerminalProgress(a, "right", {{"update", "clear"}});
        QVERIFY(!s.session(a)->terminalProgress.isEmpty());
        s.clearTerminalProgress(a, "left"); // its pane closed
        QVERIFY(Store::progressNode(*s.session(a)).isEmpty());
    }

    void terminalProgressExpires()
    {
        Store s;
        s.progressExpiryMs = 50;
        const QString a = s.addSession(s.addWorkspace("w"), "a", {});
        s.setControlProgress(a, QJsonObject{{"done", 1}, {"total", 2}});
        s.setTerminalProgress(a, "p1", {{"update", "set"}, {"progress", QJsonObject{{"percent", 40}}}});
        QVERIFY(!s.session(a)->terminalProgress.isEmpty());
        QTRY_VERIFY(s.session(a)->terminalProgress.isEmpty());
        QCOMPARE(Store::progressNode(*s.session(a))["value"].toString(), QStringLiteral("1/2"));
    }

    void anUndoneCloseDropsTheTerminalProgress()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {});
        s.select(a);
        s.setControlProgress(b, QJsonObject{{"percent", 10}});
        s.setTerminalProgress(b, "p1", {{"update", "set"}, {"progress", QJsonObject{{"percent", 40}}}});
        QVERIFY(s.softClose({b}));
        QVERIFY(s.undoClose());
        QVERIFY(s.session(b)->terminalProgress.isEmpty());
        QCOMPARE(Store::progressNode(*s.session(b))["source"].toString(), QStringLiteral("control"));
    }

    void sessionProgressCommandReadsBack()
    {
        Store s;
        FakeTerminals t;
        const QString a = call(s, t, "session.new", {}, {{"name", "x"}})["result"]["id"].toString();
        EventSource events(s);
        QSignalSpy spy(&events, &EventSource::event);
        QVERIFY(call(s, t, "session.progress", a, {{"progress", "3/7"}})["ok"].toBool());
        const QJsonObject node = call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0].toObject()["progress"].toObject();
        QCOMPARE(node["value"].toString(), QStringLiteral("3/7"));
        QCOMPARE(node["fraction"].toDouble(), 3.0 / 7);
        QCOMPARE(node["source"].toString(), QStringLiteral("control"));
        QCOMPARE(call(s, t, "session.progress", a, {{"progress", "8/7"}})["error"].toString(), QStringLiteral("invalid progress"));
        QVERIFY(call(s, t, "session.progress", a, {{"progress", "clear"}})["ok"].toBool());
        const QJsonObject cleared = call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0].toObject();
        QCOMPARE(cleared["id"].toString(), a);
        QVERIFY(!cleared.contains("progress"));
        QList<QJsonObject> progress;
        for (const QList<QVariant> &e : std::as_const(spy))
            if (e.first().toJsonObject()["kind"].toString() == QLatin1String("progress"))
                progress << e.first().toJsonObject()["payload"].toObject();
        QCOMPARE(progress.size(), 2);
        QCOMPARE(progress[0], (QJsonObject{{"name", "x"}, {"progress", "3/7"}, {"source", "control"}}));
        QCOMPARE(progress[1], (QJsonObject{{"name", "x"}}));
        QVERIFY(EventSource::kinds.contains("progress"));
    }

    void claudeAdapterRewritesForSubagents()
    {
        if (QStandardPaths::findExecutable("python3").isEmpty())
            QSKIP("the adapter reads the payload with python3");
        QTemporaryDir tmp;
        const QString log = tmp.filePath("argv"), stub = tmp.filePath("stub.sh");
        spit(stub, QStringLiteral("#!/bin/sh\necho \"$*\" > '%1'\n").arg(log));
        QFile::setPermissions(stub, QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ExeOwner);
        const auto run = [&](const QStringList &argv, const QByteArray &payload) {
            QFile::remove(log);
            QProcess p;
            QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
            env.insert("ELIS_SESSION_ID", "s1");
            env.insert("ELIS_STATUS_WRAPPER", stub);
            p.setProcessEnvironment(env);
            p.start("bash", QStringList{QStringLiteral(ELIS_SOURCE_AGENT_STATUS "/elis-claude-status.sh")} + argv);
            p.write(payload);
            p.closeWriteChannel();
            p.waitForFinished(5000);
            return slurp(log).trimmed();
        };
        const QByteArray running = R"({"hook_event_name":"Stop","background_tasks":[{"id":"t","type":"subagent","status":"running"}]})";
        QCOMPARE(run({"active", "--blink"}, R"({"hook_event_name":"PostToolUse","agent_id":"x"})"), QStringLiteral("active --blink --if-idle"));
        QCOMPARE(run({"blocked"}, R"({"hook_event_name":"PermissionRequest","agent_id":"x"})"), QStringLiteral("blocked"));
        QCOMPARE(run({"completed", "--auto-reset"}, running), QStringLiteral("active --blink"));
        QCOMPARE(run({"completed", "--auto-reset"}, R"({"hook_event_name":"Stop","background_tasks":[{"type":"subagent","status":"completed"}]})"),
                 QStringLiteral("completed --auto-reset"));
        QCOMPARE(run({"completed", "--auto-reset"}, R"({"hook_event_name":"Stop"})"), QStringLiteral("completed --auto-reset"));
        QCOMPARE(run({"active", "--blink"}, R"({"hook_event_name":"PostToolUse"})"), QStringLiteral("active --blink"));
        QCOMPARE(run({"completed", "--auto-reset"}, "not json"), QStringLiteral("completed --auto-reset"));
        QCOMPARE(run({"completed", "--auto-reset"}, {}), QStringLiteral("completed --auto-reset"));
    }

    void typeTextAndLines()
    {
        Store s;
        FakeTerminals t;
        const QString id = call(s, t, "session.new")["result"]["id"].toString();
        QVERIFY(call(s, t, "session.type", id, {{"text", "ls\n"}})["ok"].toBool());
        QCOMPARE(t.typed, QStringLiteral("ls\n"));
        QCOMPARE(t.typedPane, QStringLiteral("left"));
        QVERIFY(!call(s, t, "session.type", id, {{"text", "x"}, {"pane", "right"}})["ok"].toBool()); // no split pane
        QVERIFY(!call(s, t, "session.type", id, {{"text", "x"}, {"pane", "up"}})["ok"].toBool());
        QCOMPARE(call(s, t, "session.text", id, {{"lines", 2}})["result"]["text"].toString(), QStringLiteral("b\nc"));
        QCOMPARE(call(s, t, "session.get", id)["result"]["session"]["pid"].toInt(), 42);
    }

    void jsonRoundTripDropsLiveState()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", "/tmp");
        s.select(a);
        s.setStatus(a, "blocked");
        Store r;
        r.fromJson(s.toJson());
        QCOMPARE(r.selected, a);
        QCOMPARE(r.session(a)->cwd, QStringLiteral("/tmp"));
        QCOMPARE(r.session(a)->status, QStringLiteral("idle")); // a stale glyph must not outlive the run
    }

    void statusResetFollowsTheSetting()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), {}, {});
        s.setStatus(a, "active");
        s.keyPressed(a, Store::Key::Plain);
        QCOMPARE(s.session(a)->status, QStringLiteral("active")); // typing while the agent works keeps the glyph
        s.keyPressed(a, Store::Key::Interrupt);
        QCOMPARE(s.session(a)->status, QStringLiteral("idle"));
        s.settings.statusReset = "enter";
        s.setStatus(a, "completed");
        s.keyPressed(a, Store::Key::Plain);
        QCOMPARE(s.session(a)->status, QStringLiteral("completed"));
        s.keyPressed(a, Store::Key::Submit);
        QCOMPARE(s.session(a)->status, QStringLiteral("idle"));
    }

    void aCodexPaneTitleReportsItsTurn()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), {}, {});
        const QString spinner = QString::fromUtf8("⠋ Fix it | w"), blocked = QStringLiteral("[ ! ] Action Required | Fix it | w");
        s.setCodexPanes(a, {"left"});
        s.applyTerminalTitle(a, "left", spinner);
        QCOMPARE(s.session(a)->status, QStringLiteral("idle")); // booting before the first prompt
        s.keyPressed(a, Store::Key::Submit);
        s.applyTerminalTitle(a, "left", spinner);
        QCOMPARE(s.session(a)->status, QStringLiteral("active"));
        QVERIFY(s.session(a)->blink);
        s.applyTerminalTitle(a, "left", blocked);
        QCOMPARE(s.session(a)->status, QStringLiteral("blocked"));
        s.applyTerminalTitle(a, "left", QStringLiteral("Fix it | w"));
        QCOMPARE(s.session(a)->status, QStringLiteral("completed"));
        QVERIFY(s.session(a)->autoReset);
        s.applyTerminalTitle(a, "right", spinner);
        QCOMPARE(s.session(a)->status, QStringLiteral("completed")); // no codex in that pane
    }

    void aCodexPaneLeavesItsTitleToTheHooksAndEndsWithCodex()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), {}, {});
        s.setCodexPanes(a, {"left"});
        s.keyPressed(a, Store::Key::Submit);
        s.applyTerminalTitle(a, "left", QString::fromUtf8("⠋ w"));
        s.setCodexPanes(a, {});
        QCOMPARE(s.session(a)->status, QStringLiteral("idle")); // codex quit mid-turn
        s.setCodexPanes(a, {"left"});
        s.keyPressed(a, Store::Key::Submit);
        s.applyTerminalTitle(a, "left", QString::fromUtf8("⠋ w"));
        s.setStatus(a, "blocked"); // another pane's agent
        s.setCodexPanes(a, {});
        QCOMPARE(s.session(a)->status, QStringLiteral("blocked"));
        s.setCodexPanes(a, {"left"});
        s.keyPressed(a, Store::Key::Submit);
        s.noteStatusWriter(a, "left");
        s.applyTerminalTitle(a, "left", QString::fromUtf8("⠋ w"));
        QCOMPARE(s.session(a)->status, QStringLiteral("idle"));
    }

    void namesComeFromTheProgramUntilPinned()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), {}, QDir::tempPath());
        QCOMPARE(s.session(a)->displayName(), QFileInfo(QDir::tempPath()).fileName()); // the folder until a program names it
        s.setTitle(a, QString::fromUtf8("✳ Fix the login bug"));
        QCOMPARE(s.session(a)->displayName(), QStringLiteral("Fix the login bug"));
        s.renameSession(a, "pinned");
        s.setTitle(a, "later title");
        QCOMPARE(s.session(a)->displayName(), QStringLiteral("pinned"));
        s.renameSession(a, "");
        QCOMPARE(s.session(a)->displayName(), QStringLiteral("later title"));
        Store r;
        r.fromJson(s.toJson());
        QCOMPARE(r.session(a)->displayName(), QStringLiteral("later title")); // the agent's name survives a restart
    }

    void sessionRenameMirrorsSlashRenameToRunningAgentPane()
    {
        Store s;
        FakeTerminals t;
        const QString a = s.addSession(s.addWorkspace("w"), {}, QDir::tempPath());

        // Plain shell: renames session without typing into it.
        QVERIFY(call(s, t, "session.rename", a, {{"name", "shell"}})["ok"].toBool());
        QCOMPARE(s.session(a)->name, QStringLiteral("shell"));
        QVERIFY(t.typed.isEmpty());

        // Running agent in right split pane gets /rename <name>\n there.
        s.setAgent(a, QStringLiteral("claude"), QStringLiteral("right"));
        s.setStatus(a, QStringLiteral("completed"), false, false, false);
        QVERIFY(call(s, t, "session.rename", a, {{"name", "  fix auth\nrm -rf / "}})["ok"].toBool());
        QCOMPARE(s.session(a)->name, QStringLiteral("fix authrm -rf /"));
        QCOMPARE(t.typed, QStringLiteral("/rename fix authrm -rf /\n"));
        QCOMPARE(t.typedPane, QStringLiteral("right"));

        // Unchanged name is a no-op.
        t.typed.clear();
        QVERIFY(call(s, t, "session.rename", a, {{"name", "fix authrm -rf /"}})["ok"].toBool());
        QVERIFY(t.typed.isEmpty());

        // Blocked agent skips /rename while still renaming the Elis session.
        s.setStatus(a, QStringLiteral("blocked"), false, false, false);
        QVERIFY(call(s, t, "session.rename", a, {{"name", "waiting"}})["ok"].toBool());
        QCOMPARE(s.session(a)->name, QStringLiteral("waiting"));
        QVERIFY(t.typed.isEmpty());

        // Blank clears custom name without sending a bare /rename.
        s.setStatus(a, QStringLiteral("idle"), false, false, false);
        QVERIFY(call(s, t, "session.rename", a, {{"name", "   "}})["ok"].toBool());
        QVERIFY(s.session(a)->name.isEmpty());
        QVERIFY(t.typed.isEmpty());
    }

    void workspaceRemembersFolderForNewSessions()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("proj"), other = s.addWorkspace("other");
        const QString a = s.addSession(ws, {}, {});
        s.setCwd(a, QDir::tempPath());
        QCOMPARE(s.workspace(ws)->folder, QDir::tempPath());
        QCOMPARE(s.newSessionCwd(ws, {}), QDir::tempPath());
        QCOMPARE(s.newSessionCwd(other, {}), QDir::homePath());
        s.settings.newSessionDirectory = "home";
        QCOMPARE(s.newSessionCwd(ws, {}), QDir::homePath());
        s.settings.newSessionDirectory = "workspace";
        const auto r = call(s, t, "session.new", {}, {{"cwd", QDir::tempPath()}}); // a bare --cwd joins the workspace living there
        QCOMPARE(s.workspaceOf(r["result"]["id"].toString())->id, ws);
    }

    void moveFlagDuplicateAndMruReselection()
    {
        Store s;
        FakeTerminals t;
        const QString w1 = s.addWorkspace("a"), w2 = s.addWorkspace("b");
        const QString x = s.addSession(w1, {}, {}), y = s.addSession(w1, {}, {}), z = s.addSession(w2, {}, {});
        QVERIFY(call(s, t, "session.move", y, {{"before", z}})["ok"].toBool());
        QCOMPARE(s.workspace(w2)->sessions.first().id, y);
        QVERIFY(call(s, t, "session.flag", x, {{"mode", "on"}})["ok"].toBool());
        QVERIFY(s.session(x)->flagged);
        const QString copy = call(s, t, "session.duplicate", x)["result"]["id"].toString();
        QCOMPARE(s.workspace(w1)->sessions[1].id, copy);
        s.select(z);
        s.select(y);
        s.removeSession(y); // back to the most recent session in the same workspace, not the adjacent row
        QCOMPARE(s.selected, z);
    }

    void antigravityTitleFromItsStore()
    {
        QTemporaryDir tmp;
        const QString data = tmp.filePath("agy"), fds = tmp.filePath("fd"), id = "35cabcef-9530-4e7a-9cce-8c346cf404d5";
        QVERIFY(QDir().mkpath(data + "/presence") && QDir().mkpath(fds));
        QFile lock(data + "/presence/" + id + ".lock");
        QVERIFY(lock.open(QIODevice::WriteOnly));
        QVERIFY(QFile::link(tmp.filePath("agy/conversation_summaries.db"), fds + "/9"));
        QCOMPARE(antigravityTitle(fds, data), QString()); // no presence lock among the fds: not agy
        QVERIFY(QFile::link(lock.fileName(), fds + "/40"));
        QCOMPARE(antigravityTitle(fds, data), QString()); // agy, but no store yet
        QCOMPARE(antigravityConversation(fds, data), id);
        {
            QSqlDatabase db = QSqlDatabase::addDatabase("QSQLITE", "fixture");
            db.setDatabaseName(data + "/conversation_summaries.db");
            QVERIFY(db.open());
            QSqlQuery q(db);
            QVERIFY(q.exec("CREATE TABLE conversation_summaries (conversation_id text PRIMARY KEY, title text NOT NULL DEFAULT '')"));
            QVERIFY(q.exec("INSERT INTO conversation_summaries VALUES ('other', 'Other Task'), ('" + id + "', '')"));
            QCOMPARE(antigravityTitle(fds, data), QString()); // not titled yet
            QVERIFY(q.exec("UPDATE conversation_summaries SET title = 'Primary Colors Identification' WHERE conversation_id = '" + id + "'"));
        }
        QSqlDatabase::removeDatabase("fixture");
        QCOMPARE(antigravityTitle(fds, data), QStringLiteral("Primary Colors Identification"));
    }

    void closedClaudeSessionReopensIntoItsConversation()
    {
        QTemporaryDir tmp;
        QCOMPARE(claudeResumeLine(tmp.path(), 42), QString()); // no session file: not claude, or too old a claude
        QFile f(tmp.filePath("42.json"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write("{\"pid\":42,\"sessionId\":\"9b5503a9-4984-43de-8a91-8f8341163bef\",\"cwd\":\"/home/me/it's here\"}");
        f.close();
        const QString line = claudeResumeLine(tmp.path(), 42);
        QCOMPARE(line, QStringLiteral("cd '/home/me/it'\\''s here' && claude --resume 9b5503a9-4984-43de-8a91-8f8341163bef"));
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(R"({"sessionId":"abc"})");
        f.close();
        QCOMPARE(claudeResumeLine(tmp.path(), 42), QStringLiteral("claude --resume abc")); // no folder known: resume where the shell is
        QVERIFY(f.open(QIODevice::WriteOnly));
        f.write(R"({"sessionId":"x; rm -rf ~"})");
        f.close();
        QCOMPARE(claudeResumeLine(tmp.path(), 42), QString()); // typed into a shell: nothing but a plain token

        Store s;
        const QString ws = s.addWorkspace("w"), a = s.addSession(ws, {}, "/tmp"), b = s.addSession(ws, "plain", "/tmp");
        s.session(a)->title = "Fix the bug";
        s.session(a)->resume = line;
        s.removeSession(a);
        s.removeSession(b);
        QCOMPARE(s.closed[1].title, QStringLiteral("Fix the bug"));
        QCOMPARE(s.closed[1].resume, line);
        QCOMPARE(s.closed[0].resume, QString());
        { // the list outlives a restart
            Store r;
            r.fromJson(s.toJson());
            QCOMPARE(r.closed.size(), 2);
            QCOMPARE(r.closed[1].title, QStringLiteral("Fix the bug"));
            QCOMPARE(r.closed[1].resume, line);
            QCOMPARE(r.closed[1].closedAt, s.closed[1].closedAt);
            QCOMPARE(r.session(r.reopenClosed(r.closed[1].id))->cwd, QStringLiteral("/tmp"));
        }
        const QString again = s.reopenClosed(s.closed[1].id);
        QCOMPARE(s.takeReplay(again, false, {}), line); // typed whatever the restore mode
        QCOMPARE(s.takeReplay(again, true, {}), QString());
        QCOMPARE(s.takeReplay(s.reopenClosed(), false, {}), QString()); // a plain shell stays plain
    }

    void agentDetectionAndSpinnerStripping()
    {
        QCOMPARE(agentForArgv({"/usr/bin/claude", "--resume"}), QStringLiteral("claude"));
        QCOMPARE(agentForArgv({"node", "--max-old-space-size=4096", "/opt/codex/bin/codex"}), QStringLiteral("codex"));
        QCOMPARE(agentForArgv({"-zsh"}), QString());
        QCOMPARE(agentForGroup({{"bash", "run.sh"}, {"agy"}}), QStringLiteral("antigravity"));
        QCOMPARE(commandTitle({"/usr/bin/htop"}), QStringLiteral("htop"));
        QCOMPARE(commandTitle({"python3", "-u", "/srv/tools/serve.py", "--port", "8000"}), QStringLiteral("serve.py"));
        QCOMPARE(commandTitle({"python3", "-m", "http.server"}), QStringLiteral("http.server"));
        QCOMPARE(commandTitle({"sh", "-c", "printf hi; sleep 3"}), QStringLiteral("sh"));
        QCOMPARE(commandTitle({"-bash"}), QStringLiteral("bash"));
        QVERIFY(isInteractiveShell({"/bin/bash"}));
        QVERIFY(isInteractiveShell({"-zsh"}));
        QVERIFY(isInteractiveShell({"/usr/bin/fish", "-il"}));
        QVERIFY(!isInteractiveShell({"/usr/bin/fish", "-c", "claude"}));
        QVERIFY(!isInteractiveShell({"/bin/zsh", "-lic", "claude"}));
        QVERIFY(!isInteractiveShell({"/usr/bin/fish", "--command", "claude"}));
        QVERIFY(!isInteractiveShell({"/usr/local/bin/claude"}));
        QVERIFY(!isInteractiveShell({}));
        QCOMPARE(availableLaunchers("/a:/b", [](const QString &f) { return f == "/b/claude"; }), QStringList({"terminal", "claude"}));
        QCOMPARE(Store::stripTitleSpinner(QString::fromUtf8("✳ Claude Code")), QStringLiteral("Claude Code"));
        QCOMPARE(Store::stripTitleSpinner(QString::fromUtf8("⠋ build")), QStringLiteral("build"));
        QCOMPARE(Store::stripTitleSpinner(QStringLiteral("[ . ] Action Required | w")), QStringLiteral("Action Required | w"));
    }

    void splitShortcutsCreateTransposeAndHide()
    {
        Store s;
        const QString a = s.addSession(s.addWorkspace("w"), {}, {});
        s.toggleSplit(a, "vertical");
        QVERIFY(s.session(a)->hasSplit && s.session(a)->splitVisible);
        s.toggleSplit(a, "horizontal");
        QVERIFY(s.session(a)->splitVisible);
        QCOMPARE(s.session(a)->splitAxis, QStringLiteral("horizontal"));
        s.toggleSplit(a, "horizontal");
        QVERIFY(s.session(a)->hasSplit && !s.session(a)->splitVisible); // hidden, second shell kept
        s.toggleSplit(a, "vertical");
        QVERIFY(s.session(a)->splitVisible);
    }

    void reopenClosedKeepsTheSessionId()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        s.addSession(ws, {}, {});
        const QString b = s.addSession(ws, "pinned", QDir::tempPath());
        s.removeSession(b);
        QCOMPARE(s.reopenClosed(), b);
        QVERIFY(s.session(b));
    }

    void sessionUploadReservesUnderTheStateDir()
    {
        QTemporaryDir state;
        const bool wasSet = qEnvironmentVariableIsSet("ELIS_STATE_DIR");
        const QByteArray old = qgetenv("ELIS_STATE_DIR");
        qputenv("ELIS_STATE_DIR", state.path().toUtf8());
        Store s;
        FakeTerminals t;
        const QString id = s.addSession(s.addWorkspace("w"), {}, {});
        const QJsonObject r = call(s, t, "session.upload", id, {{"name", "a b.txt"}, {"size", 3}});
        const QString path = r["result"]["upload"]["path"].toString();
        if (wasSet)
            qputenv("ELIS_STATE_DIR", old);
        else
            qunsetenv("ELIS_STATE_DIR");
        QVERIFY2(r.value("ok").toBool(), qPrintable(r.value("error").toString()));
        QVERIFY(path.startsWith(state.path() + "/uploads/" + id + "/"));
        QVERIFY(path.endsWith("-a_b.txt"));
        QVERIFY(QFileInfo::exists(path));
        const QJsonObject big = call(s, t, "session.upload", id, {{"name", "a"}, {"size", 20971521}});
        QCOMPARE(big.value("error").toString(), QStringLiteral("file too large (max 20 MiB)"));
    }

    void reopenClosedRestoresNameDirAndPlace()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        s.addSession(ws, {}, {});
        const QString b = s.addSession(ws, "pinned", QDir::tempPath());
        s.addSession(ws, {}, {});
        s.removeSession(b);
        const QString again = s.reopenClosed();
        QCOMPARE(s.workspace(ws)->sessions[1].id, again);
        QCOMPARE(s.session(again)->displayName(), QStringLiteral("pinned"));
        QCOMPARE(s.session(again)->cwd, QDir::tempPath());
        QVERIFY(s.reopenClosed().isEmpty());
    }

    void companionsStayWithTheirParent()
    {
        Store s;
        FakeTerminals t;
        const QString w1 = s.addWorkspace("a"), w2 = s.addWorkspace("b");
        const QString p = s.addSession(w1, {}, QDir::tempPath()), other = s.addSession(w1, {}, {});
        const QString c1 = call(s, t, "session.new", {}, {{"parent", p}, {"name", "logs"}})["result"]["id"].toString();
        const QString c2 = s.addCompanion(c1, {}, {}); // a companion target means its parent
        QCOMPARE(s.session(c2)->parentId, p);
        QCOMPARE(s.session(c1)->cwd, QDir::tempPath());
        QStringList order;
        for (const auto &x : s.workspace(w1)->sessions)
            order << x.id;
        QCOMPARE(order, QStringList({p, c1, c2, other}));
        QVERIFY(!s.moveSession(c1, w2, -1)); // companions reorder only among themselves
        s.moveSession(c2, w1, 1);
        QCOMPARE(s.workspace(w1)->sessions[1].id, c2);
        s.moveSession(p, w2, -1); // the parent carries its group
        QCOMPARE(s.workspace(w2)->sessions.size(), 3);
        s.removeSession(p);
        QVERIFY(!s.session(c1) && !s.session(c2));
    }

    void pageRowsKeepTheMacsSnapshotAndRefuseTerminalCommands()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, {}, QDir::tempPath()), companion = s.addCompanion(a, {}, {}), after = s.addSession(ws, {}, {});
        const QJsonObject mac{{"url", "http://localhost:3000/"}, {"browse", true}, {"persistent", true}}; // the Mac leaves false flags out
        const QString row = s.addPageRow(companion, false, mac, {});
        QStringList order;
        for (const auto &x : s.workspace(ws)->sessions)
            order << x.id;
        QCOMPARE(order, QStringList({a, companion, row, after}));
        QCOMPARE(s.session(row)->parentId, QString());
        QCOMPARE(s.session(row)->displayName(), QStringLiteral("http://localhost:3000"));
        QCOMPARE(s.session(row)->cwd, QDir::tempPath());
        const QString pageCompanion = s.addPageRow(row, true, {{"file", "/srv/site/index.html"}, {"grantRoot", "/srv/site"}}, {});
        QCOMPARE(s.session(pageCompanion)->parentId, row);
        QCOMPARE(s.session(pageCompanion)->displayName(), QStringLiteral("index.html"));

        const QJsonArray nodes = call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"].toArray();
        QCOMPARE(nodes[2]["content"].toString(), QStringLiteral("page"));
        QVERIFY(!nodes[0].toObject().contains("content"));
        QCOMPARE(call(s, t, "session.type", row, {{"text", "x"}})["error"].toString(), QStringLiteral("session.type: not available on a page session"));
        QCOMPARE(call(s, t, "session.overlay.resize", row, {{"sizePercent", 50}})["error"].toString(),
                 QStringLiteral("session.overlay.resize: not available on a page session"));
        QCOMPARE(call(s, t, "session.attach", row)["error"].toString(), QStringLiteral("session.attach: not available on a page session"));
        QVERIFY(call(s, t, "session.rename", row, {{"name", "docs"}})["ok"].toBool());
        QVERIFY(call(s, t, "session.type", a, {{"text", "x"}})["ok"].toBool());

        Store back;
        QJsonObject saved = s.toJson();
        QCOMPARE(saved["workspaces"][0]["sessions"][2]["page"].toObject(), mac);
        QJsonArray sessions = saved["workspaces"][0]["sessions"].toArray();
        QJsonObject odd = sessions[3].toObject();
        odd.insert("page", 42);
        odd.insert("paneId", "stale");
        sessions[3] = odd;
        QJsonArray wsArray = saved["workspaces"].toArray();
        QJsonObject w0 = wsArray[0].toObject();
        w0.insert("sessions", sessions);
        wsArray[0] = w0;
        saved.insert("workspaces", wsArray);
        back.fromJson(saved);
        QCOMPARE(back.session(row)->page, mac);
        QCOMPARE(back.session(row)->name, QStringLiteral("docs"));
        const QString odd3 = odd.value("id").toString();
        QCOMPARE(back.session(odd3)->page.value("unreadable").toString(), QStringLiteral("the saved page names no file or http(s) URL this version can open"));
        QVERIFY(back.session(odd3)->paneId.isEmpty());

        back.removeSession(row);
        QCOMPARE(back.closed.first().page, mac);
        QCOMPARE(back.session(back.reopenClosed())->page, mac);
#ifdef ELIS_HAS_WEBENGINE
        QCOMPARE(call(s, t, "session.page", a, {{"markdownFile", "/a.md"}})["error"].toString(), QStringLiteral("a page session needs --html or --url"));
        QCOMPARE(call(s, t, "session.companion.page", a, {{"url", "https://x.test"}, {"width", 12.5}, {"sizePercent", 50}})["error"].toString(),
                 QStringLiteral("a page companion is full size: it takes no --pane, --size-percent, --width or --height"));
        QVERIFY(call(s, t, "session.page", a, {{"url", "https://x.test"}, {"browse", true}})["ok"].toBool());
        QCOMPARE(t.appCmd, QStringLiteral("session.page"));
        QCOMPARE(t.appArgs.value("page").toObject().value("url").toString(), QStringLiteral("https://x.test"));
        QVERIFY(t.appArgs.value("flags").toObject().value("browse").toBool());
#endif
    }

    void tintIsAColourThatPersists()
    {
        Store s;
        FakeTerminals t;
        QCOMPARE(call(s, t, "workspace.new", {}, {{"tint", "fuchsia"}})["error"].toString(),
                 QStringLiteral("invalid tint: fuchsia (red|orange|yellow|green|blue|purple|gray|teal|pink|brown|indigo|mint|#rrggbb)"));
        QCOMPARE(call(s, t, "workspace.new", {}, {{"tintOn", QJsonArray{"icon"}}})["error"].toString(), QStringLiteral("--tint-on requires --tint"));
        QVERIFY(s.workspaces.isEmpty()); // a refused tint creates nothing
        const QString ws = call(s, t, "workspace.new", {}, {{"name", "prod"}, {"tint", "Red"}})["result"]["id"].toString();
        QCOMPARE(s.workspace(ws)->tint, Tint{"red"});
        const QString a = s.addSession(ws, {}, {});
        QVERIFY(s.session(a)->tint.color.isEmpty()); // a workspace tint never reaches its sessions
        QVERIFY(call(s, t, "session.tint", a, {{"mode", "set"}, {"tint", "blue"}})["ok"].toBool());
        QCOMPARE(call(s, t, "session.tint", a, {{"mode", "clear"}, {"tint", "red"}})["error"].toString(),
                 QStringLiteral("session.tint clear takes no color or placement"));
        QCOMPARE(call(s, t, "session.tint", a, {{"mode", "set"}, {"tint", "red"}, {"tintOn", QJsonArray{"strip"}}})["error"].toString(),
                 QStringLiteral("invalid tint placement: strip (icon,name)"));
        const auto node = call(s, t, "tree")["result"]["tree"]["workspaces"][0];
        QCOMPARE(node["tint"].toString(), QStringLiteral("red"));
        QCOMPARE(node["tintOn"].toArray(), (QJsonArray{"icon", "name"})); // as on the Mac: a tint colours both
        QCOMPARE(node["sessions"][0]["tint"].toString(), QStringLiteral("blue"));
        // a placement is accepted and dropped, a hex normalized
        QVERIFY(call(s, t, "session.tint", a, {{"mode", "set"}, {"tint", "FF8800"}, {"tintOn", QJsonArray{"name"}}})["ok"].toBool());
        QCOMPARE(s.session(a)->tint, Tint{"#ff8800"});
        QVERIFY(call(s, t, "session.tint", a, {{"mode", "set"}, {"tint", "Teal"}})["ok"].toBool());
        QCOMPARE(s.session(a)->tint, Tint{"teal"});
        s.setTint(a, "#ABCDEF");
        QCOMPARE(s.session(s.duplicateSession(a, {}))->tint, Tint{}); // a duplicate starts untinted
        Store r;
        r.fromJson(s.toJson());
        QCOMPARE(r.session(a)->tint, Tint{"#abcdef"});
        QVERIFY(call(s, t, "session.tint", a, {{"mode", "clear"}})["ok"].toBool());
        QVERIFY(!call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0].toObject().contains("tint"));
    }

    void sidebarDensityToggleAndReadBack()
    {
        Store s;
        FakeTerminals t;
        QCOMPARE(call(s, t, "tree")["result"]["tree"]["sidebarDensity"].toString(), QStringLiteral("default"));
        QCOMPARE(call(s, t, "sidebar.density")["result"]["text"].toString(), QStringLiteral("compact")); // toggle
        QCOMPARE(call(s, t, "sidebar.density", {}, {{"mode", "default"}})["result"]["text"].toString(), QStringLiteral("default"));
        QCOMPARE(call(s, t, "sidebar.density", {}, {{"mode", "x"}})["error"].toString(), QStringLiteral("invalid sidebar density: x"));
        QCOMPARE(s.settings.sidebarDensity, QStringLiteral("default"));
    }

    void keepAwakeToggleAndReadBack()
    {
        Store s;
        FakeTerminals t;
        QVERIFY(call(s, t, "tree")["result"]["tree"]["keepAwake"].toBool());
        QCOMPARE(call(s, t, "settings.keep-awake")["result"]["text"].toString(), QStringLiteral("off")); // toggle
        QVERIFY(!call(s, t, "tree")["result"]["tree"]["keepAwake"].toBool(true));
        QCOMPARE(call(s, t, "settings.keep-awake", {}, {{"mode", "on"}})["result"]["text"].toString(), QStringLiteral("on"));
        QCOMPARE(call(s, t, "settings.keep-awake", {}, {{"mode", "x"}})["error"].toString(), QStringLiteral("invalid keep-awake mode: x"));
        QVERIFY(s.settings.preventSleepWhileActive);
    }

    void browserLinksSetReadAndRefuse()
    {
        Store s;
        FakeTerminals t;
#ifdef ELIS_HAS_WEBENGINE
        QCOMPARE(call(s, t, "tree")["result"]["tree"]["linkOpenMode"].toString(), QStringLiteral("browser"));
        QCOMPARE(call(s, t, "browser.links")["result"]["text"].toString(), QStringLiteral("browser"));
        QCOMPARE(call(s, t, "browser.links", {}, {{"mode", "overlay75"}})["result"]["text"].toString(), QStringLiteral("overlay75"));
        QCOMPARE(s.settings.linkOpenMode, QStringLiteral("overlay75"));
        QCOMPARE(call(s, t, "tree")["result"]["tree"]["linkOpenMode"].toString(), QStringLiteral("overlay75"));
        QCOMPARE(call(s, t, "browser.links", {}, {{"mode", "tab"}})["error"].toString(), QStringLiteral("invalid link mode: tab"));
        QCOMPARE(call(s, t, "browser.links", "active", {{"mode", "overlay"}})["error"].toString(), QStringLiteral("browser.links takes no target or --window"));
        QCOMPARE(s.settings.linkOpenMode, QStringLiteral("overlay75"));
        QCOMPARE(call(s, t, "browser.links", {}, {{"mode", "browser"}})["result"]["text"].toString(), QStringLiteral("browser"));
        QVERIFY(s.settings.linkOpenMode.isEmpty()); // as the Settings picker stores it
        QVERIFY(call(s, t, "browser.clear")["ok"].toBool());
        QCOMPARE(t.appCmd, QStringLiteral("browser.clear"));
#else
        QVERIFY(!call(s, t, "tree")["result"]["tree"].toObject().contains("linkOpenMode"));
        for (const char *cmd : {"browser.links", "browser.clear"})
            QVERIFY2(call(s, t, cmd)["error"].toString().startsWith(QLatin1String(cmd) + QStringLiteral(" is not supported on this platform (")), cmd);
#endif
    }

    void workspaceFocusFilterAndSuspend()
    {
        Store s;
        FakeTerminals t;
        const QString w1 = s.addWorkspace("a"), w2 = s.addWorkspace("b");
        const QString a1 = s.addSession(w1, {}, {}), a2 = s.addSession(w1, {}, {}), b1 = s.addSession(w2, {}, {});
        s.select(a2);
        s.select(b1);
        QVERIFY(call(s, t, "workspace.focus", "a", {{"mode", "add"}})["ok"].toBool());
        QVERIFY(!s.focusEnabled); // marking never narrows on its own
        QCOMPARE(s.selected, b1);
        QVERIFY(call(s, t, "workspace.filter", {}, {{"mode", "on"}})["ok"].toBool());
        QCOMPARE(s.selected, a2); // the narrowing hid b1: back to the most recent session still on screen
        QCOMPARE(s.visibleWorkspaces().size(), 1);
        QString err;
        QCOMPARE(s.go("next", &err), a1);
        QCOMPARE(s.go("next", &err), a2); // navigation wraps inside the filter
        const auto tree = call(s, t, "tree")["result"]["tree"];
        QVERIFY(tree["workspaceFilter"].toBool());
        QVERIFY(tree["workspaces"][0]["focused"].toBool());
        QVERIFY(!tree["workspaces"][1].toObject().contains("focused"));
        const QString w3 = s.addWorkspace("c"); // created under the filter, so it joins the set
        QVERIFY(s.focused.contains(w3));
        s.select(b1);
        QVERIFY(!s.focusEnabled && s.focused.size() == 2); // selecting outside suspends, the set stays
        Store r;
        r.fromJson(s.toJson());
        QCOMPARE(r.focused, s.focused);
        s.removeWorkspace(w3);
        s.focusWorkspace(w1, "toggle");
        QVERIFY(s.isSoleFocus(w1));
        s.focusWorkspace(w1, "toggle");
        QVERIFY(s.focused.isEmpty() && !s.focusEnabled);
        s.setFilter(true);
        QVERIFY(!s.focusEnabled); // an empty set is never applied
        QVERIFY(!call(s, t, "workspace.focus", "a", {{"mode", "sideways"}})["ok"].toBool());
    }

    void undoCloseRestoresInPlaceWithinTheGrace()
    {
        Store s;
        FakeTerminals t;
        s.graceMs = 50;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, {}, {}), p = s.addSession(ws, "parent", {}), c = s.addCompanion(p, {}, {});
        s.select(a);
        s.select(p);
        QSignalSpy removed(&s, &Store::sessionRemoved);
        QVERIFY(s.softClose({p}));
        QVERIFY(!s.session(p) && !s.session(c)); // the group leaves the tree
        QCOMPARE(s.selected, a);
        QCOMPARE(removed.count(), 0); // the terminals live on through the grace
        QVERIFY(s.undoClose());
        QStringList order;
        for (const auto &x : s.workspace(ws)->sessions)
            order << x.id;
        QCOMPARE(order, QStringList({a, p, c}));
        QCOMPARE(s.selected, p);
        QVERIFY(!s.undoClose());

        const auto r = call(s, t, "session.close", c, {{"undoable", true}});
        QVERIFY(r["result"]["undoable"].toBool());
        QTRY_COMPARE(removed.count(), 1); // the grace expired: final, and reopenable
        QVERIFY(!s.undoClose());
        QCOMPARE(s.closed.size(), 1);
        s.settings.closeUndo = false;
        QVERIFY(!call(s, t, "session.close", a, {{"undoable", true}})["result"]["undoable"].toBool());
        QVERIFY(!s.session(a));

        const QString other = s.addWorkspace("other");
        s.focusWorkspace(ws, "add");
        QVERIFY(s.softRemoveWorkspace(ws));
        QCOMPARE(s.workspaces.size(), 1);
        QVERIFY(s.focused.isEmpty());
        QVERIFY(s.undoClose());
        QCOMPARE(s.workspaces.first().id, ws);
        QVERIFY(s.focused.contains(ws));
        Q_UNUSED(other);
    }

    void duplicateAsCompanionCopiesTheLayout()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        const QString src = s.addSession(ws, {}, {});
        s.select(src);
        s.setSplit(src, true, false, "horizontal");
        s.session(src)->splitRatio = 0.3;
        t.refuse = "right";
        QVERIFY(!call(s, t, "session.companion.duplicate", src)["ok"].toBool());
        QCOMPARE(s.workspace(ws)->sessions.size(), 1); // one refused pane creates nothing
        t.refuse.clear();
        QSignalSpy layout(&s, &Store::paneLayoutChanged);
        const auto r = call(s, t, "session.companion.duplicate", src, {{"noSelect", true}});
        const Session *copy = s.session(r["result"]["id"].toString());
        QCOMPARE(r["result"]["parent"].toString(), src);
        QCOMPARE(copy->cwd, QDir::tempPath());
        QVERIFY(copy->command.isEmpty()); // a shell in the left pane gives a plain shell
        QVERIFY(copy->hasSplit && copy->splitVisible);
        QCOMPARE(copy->splitAxis, QStringLiteral("horizontal"));
        QCOMPARE(copy->splitRatio, 0.3);
        QCOMPARE(copy->splitCommand, QStringLiteral("exec 'top'"));
        QCOMPARE(layout.count(), 1);
        QCOMPARE(s.selected, src);
    }

    void overlayAndHudArgumentsFollowMaster()
    {
        Store s;
        FakeTerminals t;
        const QString id = call(s, t, "session.new")["result"]["id"].toString();
        auto error = [&](const QString &cmd, const QJsonObject &args) { return call(s, t, cmd, id, args)["error"].toString(); };
        QCOMPARE(error("session.overlay.open", {}), QStringLiteral("session.overlay.open requires a command"));
        QCOMPARE(error("session.overlay.open", {{"command", "top"}, {"sizePercent", 0}}), QStringLiteral("session.overlay.open: --size-percent must be 1...100"));
        QCOMPARE(error("session.overlay.open", {{"command", "top"}, {"sizePercent", 50}, {"pane", "left"}}),
                 QStringLiteral("session.overlay.open: --pane is mutually exclusive with --size-percent"));
        QCOMPARE(error("session.overlay.open", {{"command", "top"}, {"color", "red"}}), QStringLiteral("invalid color: red (#rrggbb)"));
#ifdef ELIS_HAS_WEBENGINE
        // ElisCore's source check, ahead of the slot's own
        QCOMPARE(error("session.overlay.open", {{"html", "x.html"}}), QStringLiteral("session.overlay.open: html file must be an absolute path"));
        QCOMPARE(error("session.overlay.open", {{"url", "https://example.org"}, {"chromeless", true}}),
                 QStringLiteral("session.overlay.open: --chromeless with --url requires a loopback host: 127.0.0.1, ::1 or localhost"));
        QCOMPARE(error("session.overlay.open", {{"html", "/a.html"}, {"browse", true}}), QStringLiteral("session.overlay.open: --browse requires --url"));
        QCOMPARE(error("session.overlay.open", {{"navigation", true}}), QStringLiteral("session.overlay.open: --navigation requires --html, --url or --markdown"));
        QCOMPARE(error("session.overlay.open", {{"line", 3}}), QStringLiteral("session.overlay.open: --line requires --text"));
        QCOMPARE(error("session.overlay.open", {{"textFile", "/a.log"}, {"tail", 0}}), QStringLiteral("session.overlay.open: --tail must be 1...100000"));
        QVERIFY(call(s, t, "session.overlay.open", id, {{"image", "/a/../b.png"}})["ok"].toBool());
        QCOMPARE(t.appArgs["page"].toObject(), (QJsonObject{{"kind", "image"}, {"path", "/b.png"}}));
        QVERIFY(call(s, t, "session.overlay.open", id, {{"textFile", "/a.log"}, {"followFile", true}})["ok"].toBool());
        QCOMPARE(t.appArgs["pageLog"].toObject(), (QJsonObject{{"tail", 5000}, {"follow", true}}));
        // only ElisCore's check names a page: one the caller sends is dropped
        QVERIFY(call(s, t, "session.overlay.open", id, {{"command", "top"}, {"page", QJsonObject{{"kind", "document"}, {"path", "/x.html"}}}})["ok"].toBool());
        QVERIFY(!t.appArgs.contains("page"));
        QCOMPARE(error("session.overlay.search", {}), QStringLiteral("session.overlay.search needs text, --next, --prev or --close"));
        QCOMPARE(error("session.overlay.follow", {{"mode", "up"}}), QStringLiteral("invalid overlay follow mode: up"));
        QCOMPARE(error("session.overlay.changes", {}), QStringLiteral("session.overlay.changes requires to next or prev"));
        QVERIFY(call(s, t, "session.overlay.search", id, {{"text", "needle"}})["ok"].toBool());
        QCOMPARE(t.appArgs["action"].toObject(), (QJsonObject{{"kind", "search"}, {"search", "query"}, {"query", "needle"}}));
        QCOMPARE(error("session.overlay.open", {{"url", "https://example.org"}, {"browse", true}, {"chromeless", true}}),
                 QStringLiteral("session.overlay.open: --chromeless cannot be combined with --browse"));
        QCOMPARE(error("session.overlay.open", {{"html", "/a.html"}, {"persistent", true}}), QStringLiteral("session.overlay.open: --persistent requires --url"));
        QVERIFY(call(s, t, "session.overlay.open", id, {{"url", "https://example.org"}, {"browse", true}, {"persistent", true}})["ok"].toBool());
        QVERIFY(t.appArgs["browse"].toBool() && t.appArgs["persistent"].toBool());
        QVERIFY(call(s, t, "session.overlay.open", id, {{"command", "top"}, {"sizePercent", 50}, {"width", 400.5}})["ok"].toBool());
        QCOMPARE(error("session.overlay.navigate", {{"to", "up"}}), QStringLiteral("session.overlay.navigate requires back, forward, browser or finder"));
        QCOMPARE(error("session.overlay.submit", {}), QStringLiteral("session.overlay.submit requires a value"));
        QCOMPARE(call(s, t, "session.overlay.result", {}, {{"page", "nope"}})["error"].toString(), QStringLiteral("invalid page id"));
        QCOMPARE(call(s, t, "session.overlay.result", {}, {{"page", "6A2F41A3-C54B-4B30-8E0D-6C7E1B4E7A10"}})["error"].toString(), QStringLiteral("no such page"));
        QVERIFY(call(s, t, "session.overlay.open", id, {{"url", "http://127.0.0.1:8000/"}, {"navigation", true}})["ok"].toBool());
        QCOMPARE(t.appArgs["page"].toObject(), (QJsonObject{{"kind", "url"}, {"url", "http://127.0.0.1:8000/"}}));
#else
        QVERIFY(error("session.overlay.open", {{"html", "x.html"}}).contains("qt6-webengine-dev"));
#endif
        QCOMPARE(error("session.overlay.open", {{"command", "top"}, {"pane", "right"}}), QStringLiteral("session has no split"));
        QCOMPARE(error("session.overlay.resize", {}), QStringLiteral("session.overlay.resize requires --size-percent, --width/--height or --full"));
        QCOMPARE(error("session.overlay.resize", {{"full", true}, {"sizePercent", 40}}),
                 QStringLiteral("session.overlay.resize: --full is mutually exclusive with --size-percent"));
        QCOMPARE(error("session.hud.open", {}), QStringLiteral("session.hud.open requires a message"));
        QCOMPARE(error("session.hud.open", {{"message", "a\nb"}}), QStringLiteral("hud text must not contain control characters"));
        QCOMPARE(error("session.hud.open", {{"message", QString(257, 'x')}}), QStringLiteral("hud message too long (max 256 characters)"));
        QCOMPARE(error("session.hud.open", {{"message", "m"}, {"fontSize", 5}}), QStringLiteral("session.hud.open: --font-size must be 6...72 points"));
        QCOMPARE(error("session.hud.update", {{"message", "m"}, {"fontSize", 12}}),
                 QStringLiteral("session.hud.update: --font-size is fixed at open; reopen the hud to change it"));
        QCOMPARE(error("session.hud.open", {{"message", "m"}, {"hideAfter", 90000}}), QStringLiteral("session.hud.open: --hide-after must be 0...86400 seconds"));
        QVERIFY(error("session.hud.open", {{"message", "m"}, {"position", "middle"}}).startsWith("invalid position: middle"));
        QVERIFY(error("session.hud.open", {{"message", "m"}, {"spinner", "wheel"}}).startsWith("invalid spinner: wheel"));

        QVERIFY(call(s, t, "session.hud.open", id, {{"message", "a\nb"}, {"markdown", true}, {"position", "top"}, {"spinner", true}, {"pane", "primary"}})["ok"].toBool());
        QCOMPARE(t.appCmd, QStringLiteral("session.hud.open"));
        QCOMPARE(t.appArgs["position"].toString(), QStringLiteral("top-center"));
        QCOMPARE(t.appArgs["spinner"].toString(), QStringLiteral("bar"));
        QCOMPARE(t.appArgs["pane"].toString(), QStringLiteral("left"));
        QVERIFY(call(s, t, "session.overlay.open", id, {{"command", "top"}, {"follow", true}})["ok"].toBool());
        QVERIFY(call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0]["overlay"].toBool()); // the app's read-back joins the node
    }

    void restoreCapturesProgramsNotIdleShellsAndReplaysOnce()
    {
        QCOMPARE(Restore::captured({"-zsh"}, "/bin/zsh"), QStringList());
        QCOMPARE(Restore::captured({"/usr/bin/fish", "-l", "-i"}, "/bin/bash"), QStringList());
        QCOMPARE(Restore::captured({"bash", "script.sh"}, "/bin/bash"), (QStringList{"bash", "script.sh"}));
        QCOMPARE(Restore::captured({"-myshell"}, "/opt/myshell"), QStringList());
        QCOMPARE(Restore::captured({"claude", "--resume"}, "/bin/bash"), (QStringList{"claude", "--resume"}));
        const QStringList deny = Restore::parseDenylist(QString::fromUtf8(Restore::starterDenylist));
        QCOMPARE(deny, (QStringList{"tmux", "screen", "zellij"}));
        QVERIFY(!Restore::shouldRestore({"/usr/bin/tmux", "attach"}, deny));
        QVERIFY(!Restore::shouldRestore({"vim", "a\tb"}, deny));
        QVERIFY(Restore::shouldRestore({"vim", "it's"}, deny));
        QCOMPARE(Restore::shellQuoted({"vim", "it's"}), QStringLiteral("'vim' 'it'\\''s'"));

        Store s;
        FakeTerminals t;
        const QString id = call(s, t, "session.new")["result"]["id"].toString();
        t.argv.insert("main", {"htop", "-d", "5"});
        QCOMPARE(call(s, t, "restore.capture")["error"].toString(), QStringLiteral("restore.capture requires rerun mode; configured restore mode is live"));
        QCOMPARE(call(s, t, "restore.mode", {}, {{"mode", "sometimes"}})["error"].toString(), QStringLiteral("invalid restore mode: sometimes"));
        const QJsonObject mode = call(s, t, "restore.mode", {}, {{"mode", "rerun"}})["result"]["restore"].toObject();
        QCOMPARE(mode["configured"].toString(), QStringLiteral("rerun"));
        QVERIFY(mode["restartRequired"].toBool());
        QCOMPARE(call(s, t, "restore.capture")["result"]["count"].toInt(), 1);

        Store next;
        next.fromJson(s.toJson());
        QCOMPARE(next.restoreModeAtLaunch, QStringLiteral("rerun"));
        QCOMPARE(next.takeReplay(id, false, deny), QStringLiteral("'htop' '-d' '5'"));
        QCOMPARE(next.takeReplay(id, false, deny), QString()); // consumed
        QVERIFY(!next.toJson()["workspaces"][0]["sessions"][0].toObject().contains("foregroundCommand"));

        QCOMPARE(call(s, t, "session.restore", id, {{"mode", "set"}, {"command", "a\tb"}})["error"].toString(),
                 QStringLiteral("command must not contain control characters"));
        QCOMPARE(call(s, t, "session.restore", id, {{"mode", "set"}, {"pane", "right"}, {"command", "x"}})["error"].toString(), QStringLiteral("session has no split"));
        QVERIFY(call(s, t, "session.restore", id, {{"mode", "set"}, {"command", "tmux attach"}})["ok"].toBool());
        QCOMPARE(call(s, t, "session.get", id)["result"]["session"]["restoreCommand"].toString(), QStringLiteral("tmux attach"));
        Store pinned;
        pinned.fromJson(s.toJson());
        QCOMPARE(pinned.takeReplay(id, false, deny), QStringLiteral("tmux attach")); // a pin beats the capture and the denylist
        QVERIFY(call(s, t, "restore.clear")["ok"].toBool());
        QVERIFY(s.session(id)->foreground.isEmpty());
        QCOMPARE(call(s, t, "restore.mode", {}, {{"mode", "live"}})["result"]["restore"]["configured"].toString(), QStringLiteral("live"));
        Store live;
        live.fromJson(s.toJson());
        QCOMPARE(call(live, t, "restore.mode")["result"]["restore"]["active"].toString(), QStringLiteral("live"));
    }

    void zmxPayloadRunsOnlyWhenTheAttachCreatesTheDaemon_data()
    {
        QTest::addColumn<QString>("login");
        QTest::newRow("sh") << QStringLiteral("/bin/sh");
        QTest::newRow("bash") << QStringLiteral("/bin/bash");
        if (QFileInfo(QStringLiteral("/usr/bin/fish")).isExecutable())
            QTest::newRow("fish") << QStringLiteral("/usr/bin/fish");
    }

    void zmxPayloadRunsOnlyWhenTheAttachCreatesTheDaemon()
    {
        QFETCH(QString, login);
        ZmxNamespace ns;
        const QString pane = ns.pane(), mark = ns.state.filePath("ran");
        const Zmx::Attach a = Zmx::attach(ns.state.path(), pane, login, QStringLiteral("echo once >> %1").arg(mark), {}, false);
        ns.dir = a.set.value("ZMX_DIR");
        QVERIFY(a.error.isEmpty());
        QVERIFY(ns.dir.startsWith(qEnvironmentVariable("XDG_RUNTIME_DIR", QStringLiteral("/tmp")) + QStringLiteral("/elis-zmx-")));
        QCOMPARE(a.argv.mid(1, 2), (QStringList{"attach", a.daemon}));
        QVERIFY(a.daemon.startsWith(QLatin1String("elis-")) && a.daemon.size() == 37);
        QVERIFY(!a.set.value("ZMX_MANAGED").isEmpty() && !a.set.contains("ZMX_MANAGED_CLAIM") && a.unset.contains("ZMX_MANAGED_CLAIM"));
        QProcess first;
        startClient(first, a.set, a.argv);
        QTRY_VERIFY(QFile::exists(mark));
        QTRY_VERIFY(Zmx::shellPid(ns.state.path(), pane) > 0);
        const int shell = Zmx::shellPid(ns.state.path(), pane);
        first.kill();
        first.waitForFinished();
        QTRY_COMPARE(clients(ns.state.path(), a.daemon), 0); // the daemon outlives its client

        const Zmx::Attach again = Zmx::attach(ns.state.path(), pane, login, QStringLiteral("echo twice >> %1").arg(mark), {}, false);
        QProcess second;
        startClient(second, again.set, again.argv);
        QTRY_COMPARE(clients(ns.state.path(), a.daemon), 1);
        QCOMPARE(Zmx::shellPid(ns.state.path(), pane), shell); // the same shell, not a new one
        QFile f(mark);
        QVERIFY(f.open(QIODevice::ReadOnly));
        QCOMPARE(f.readAll(), QByteArray("once\n")); // a surviving daemon ignores the payload

        second.write("exit\r"); // the shell's exit ends the daemon, and with it the pane's client
        QTRY_COMPARE(clients(ns.state.path(), a.daemon), -1);
        QTRY_COMPARE(second.state(), QProcess::NotRunning);
    }

    void zmxKillEndsAForegroundJobIgnoringHangup()
    {
        ZmxNamespace ns;
        const QString pane = ns.pane(), pidFile = ns.state.filePath("job.pid");
        // set -m gives the job its own process group in front of the shell's, as an interactive shell does
        createDetached(ns, pane, QStringLiteral("set -m; sh -c 'trap \"\" HUP; echo $$ > %1; exec sleep 60'; exit").arg(pidFile));
        const auto readJob = [&] {
            QFile f(pidFile);
            return f.open(QIODevice::ReadOnly) ? f.readAll().trimmed().toInt() : 0;
        };
        QTRY_VERIFY(readJob() > 1);
        const int job = readJob();
        QTRY_COMPARE(Zmx::foregroundPid(Zmx::shellPid(ns.state.path(), pane)), job);
        Zmx::kill(ns.state.path(), {pane});
        QTRY_VERIFY(::kill(job, 0) != 0);
    }

    void zmxLaunchReapFollowsTheRequestedMode()
    {
        ZmxNamespace ns;
        const QString claimed = ns.pane(), stray = ns.pane();
        const QString a = createDetached(ns, claimed, QStringLiteral("exec sleep 60")), b = createDetached(ns, stray, QStringLiteral("exec sleep 60"));
        QTRY_COMPARE(clients(ns.state.path(), b), 0);
        Zmx::reap(ns.state.path(), QStringLiteral("live"), std::nullopt); // an unreadable window file: nothing is safe to end
        QCOMPARE(clients(ns.state.path(), b), 0);
        Zmx::reap(ns.state.path(), QStringLiteral("live"), QStringList{claimed});
        QCOMPARE(clients(ns.state.path(), a), 0);
        QCOMPARE(clients(ns.state.path(), b), -1);
        Zmx::reap(ns.state.path(), QStringLiteral("none"), QStringList{claimed}); // Fresh shells claims nothing
        QCOMPARE(clients(ns.state.path(), a), -1);
    }

    void zmxRoleReportsCoverAPaneThatDoesNotLead()
    {
        ZmxNamespace ns;
        const QString pane = ns.pane();
        const Zmx::Attach a = Zmx::attach(ns.state.path(), pane, QStringLiteral("/bin/sh"), {}, {}, false);
        ns.dir = a.set.value("ZMX_DIR");
        QProcess mine;
        startClient(mine, a.set, a.argv);
        const QString nonce = a.set.value("ZMX_MANAGED");
        QByteArray seen;
        const auto report = [&](const QString &role) {
            const QByteArray marker = QStringLiteral("\x1b]2;zmx-role;%1:%2:").arg(nonce, role).toUtf8();
            const qsizetype at = (seen += mine.readAllStandardOutput()).lastIndexOf(marker);
            return at < 0 ? QString() : QString::fromUtf8(seen.mid(at + 4, seen.indexOf("\x1b\\", at) - at - 4));
        };
        QTRY_VERIFY(!report("leader").isEmpty());
        QVERIFY(!Zmx::report(pane, report("leader")).covered);
        QCOMPARE(Zmx::lead(pane).role, QStringLiteral("leader"));

        QMap<QString, QString> other = a.set; // another client claims the lead, as a phone will
        other.insert("ZMX_MANAGED", QStringLiteral("phone"));
        other.insert("ZMX_MANAGED_CLAIM", QStringLiteral("1"));
        QProcess phone;
        startClient(phone, other, a.argv);
        QTRY_VERIFY(!report("follower").isEmpty());
        const Zmx::Lead covered = Zmx::report(pane, report("follower"));
        QVERIFY(covered.report && covered.changed && covered.covered);
        QCOMPARE(covered.role, QStringLiteral("follower"));
        QVERIFY(!Zmx::report(pane, report("follower")).changed); // the same report twice changes nothing
        QVERIFY(!Zmx::report(pane, QStringLiteral("zmx-role;forged:leader:99")).changed); // another attachment's nonce
        QVERIFY(!Zmx::report(pane, QStringLiteral("vim")).report);
        QString error; // a follower's own keys are dropped; the daemon takes them, and its screen is the one to read
        QVERIFY2(Zmx::type(ns.state.path(), pane, QStringLiteral("echo T=$((1+2))\n"), &error), qPrintable(error));
        QTRY_VERIFY(Zmx::screen(ns.state.path(), pane, false, 0).value_or(QString()).contains(QLatin1String("T=3")));
        QVERIFY(Zmx::screen(ns.state.path(), pane, true, 0).value_or(QString()).contains(QLatin1String("T=3")));
        const QJsonObject node = Zmx::surface(
            {{"id", "surface:s1:left"}, {"kind", "left"}, {"active", true}, {"visible", true}, {"backedByZmx", true}, {"paneID", pane}});
        QCOMPARE(node, (QJsonObject{{"id", "surface:s1:left"}, {"kind", "left"}, {"active", true}, {"visible", true}, {"backedByZmx", true},
                                    {"paneID", pane}, {"lead", "follower"}}));
        Zmx::forget(pane);
        QVERIFY(!Zmx::lead(pane).covered);
        phone.kill();
        mine.kill();
        phone.waitForFinished();
        mine.waitForFinished();
        QCOMPARE(Zmx::surface({{"id", "x"}, {"kind", "right"}, {"active", false}, {"visible", false}, {"backedByZmx", false}, {"paneID", ""}}),
                 (QJsonObject{{"id", "x"}, {"kind", "right"}, {"active", false}, {"visible", false}, {"backedByZmx", false}}));
    }

    void zmxRoleReportsAreReadFromRawOutput()
    {
        QByteArray carry;
        QCOMPARE(Zmx::roleReports(&carry, "\x1b[2J\x1b]2;zmx-role;n1:leader:3\x1b\\hi\x1b]2;agent\a\x1b]2;zmx-role;n1:follower:4\a"),
                 (QStringList{"zmx-role;n1:leader:3", "zmx-role;n1:follower:4"}));
        QVERIFY(Zmx::roleReports(&carry, "x\x1b]2;zm").isEmpty());
        QVERIFY(Zmx::roleReports(&carry, "x-role;n1:unowned:5\x1b").isEmpty());
        QCOMPARE(Zmx::roleReports(&carry, "\\\x1b]2;title\a"), QStringList{"zmx-role;n1:unowned:5"});
        QVERIFY(Zmx::roleReports(&carry, "\x1b]2;zmx-role;" + QByteArray(300, 'n')).isEmpty());
        QVERIFY(carry.isEmpty()); // too long to be a report
        QVERIFY(Zmx::roleReports(&carry, ":leader:6\x1b\\").isEmpty());
    }

    void sessionAttachRefusesInTheMacsOrder()
    {
        Store s;
        FakeTerminals t;
        const QString id = s.addSession(s.addWorkspace("w"), {}, QDir::homePath());
        const auto error = [&](const QString &target, const QJsonObject &args) { return call(s, t, "session.attach", target, args).value("error").toString(); };
        QCOMPARE(error("nope", {{"pane", "scratch"}}), QStringLiteral("invalid pane: scratch")); // the pane is parsed first
        QVERIFY(error("nope", {}).contains(QLatin1String("nope")));
        QCOMPARE(error(id, {}), QStringLiteral("session not realized")); // never shown: no pane id yet
        s.session(id)->paneId = QUuid::createUuid().toString(QUuid::WithoutBraces);
        QCOMPARE(error(id, {}), QStringLiteral("session not realized"));
        QCOMPARE(error(id, {{"pane", "right"}}), QStringLiteral("session has no split pane"));
        QCOMPARE(error(id, {{"paneID", "x"}}), QStringLiteral("unknown pane id: x"));
        s.session(id)->splitPaneId = QStringLiteral("b"); // a closed split's id names nothing
        QCOMPARE(error(id, {{"paneID", "b"}}), QStringLiteral("unknown pane id: b"));
        t.backings.insert(id + ":left", Terminals::Backing::Plain);
        QCOMPARE(error(id, {}), QStringLiteral("%1 is not a Live session").arg(id));
        s.select(id);
        QCOMPARE(error({}, {{"pane", "top"}}), QStringLiteral("active is not a Live session"));
        s.session(id)->hasSplit = true; // --pane-id wins over --pane
        QCOMPARE(error(id, {{"pane", "left"}, {"paneID", "b"}}), QStringLiteral("session not realized"));
    }

    void sessionAttachAnswersAViewerOrAClaimAndRefusesAnOutdatedDaemon()
    {
        ZmxNamespace ns;
        qputenv("ELIS_STATE_DIR", ns.state.path().toUtf8());
        Store s;
        FakeTerminals t;
        const QString id = s.addSession(s.addWorkspace("w"), {}, QDir::homePath()), pane = ns.pane();
        s.session(id)->paneId = pane;
        t.backings.insert(id + ":left", Terminals::Backing::Live);
        const QJsonObject viewer = call(s, t, "session.attach", id).value("result").toObject().value("attach").toObject();
        const QString daemon = Zmx::daemonName(ns.state.path(), pane);
        QCOMPARE(viewer.value("paneID").toString(), pane);
        QCOMPARE(viewer.value("remote").toBool(true), false);
        QVERIFY(!viewer.contains("nonce") && !viewer.contains("origin"));
        const QStringList argv = viewer.value("argv").toVariant().toStringList(), screen = viewer.value("screen").toVariant().toStringList();
        QVERIFY2(argv.contains(Zmx::executable()) && argv.contains(daemon) && argv.contains("ZMX_MANAGED_FOLLOW=1"), qPrintable(argv.join(' ')));
        QCOMPARE(screen.mid(screen.size() - 3), (QStringList{Zmx::executable(), "screen", daemon}));
        const QJsonObject claim = call(s, t, "session.attach", id, {{"claim", true}}).value("result").toObject().value("attach").toObject();
        const QString nonce = claim.value("nonce").toString();
        QVERIFY(!nonce.isEmpty());
        QVERIFY(claim.value("argv").toVariant().toStringList().contains("ZMX_MANAGED=" + nonce));
        QVERIFY(claim.value("argv").toVariant().toStringList().contains("ZMX_MANAGED_CLAIM=1"));

        QCOMPARE(createDetached(ns, pane, QStringLiteral("sleep 30")), daemon);
        QTest::qWait(1100); // zmx dates a daemon in whole seconds
        Zmx::recordBuild(ns.state.path()); // a first run of this build, after the daemon started
        QVERIFY(QFile::exists(ns.state.filePath("zmx-build.json")));
        QCOMPARE(call(s, t, "session.attach", id).value("error").toString(),
                 QStringLiteral("session predates this version; restart it to watch it on the phone"));
        QVERIFY(call(s, t, "session.attach", id, {{"pane", "split"}}).value("error").toString() == QStringLiteral("session has no split pane"));
        qunsetenv("ELIS_STATE_DIR");
    }

    void phoneRelayLinesCountViewersAndLeads()
    {
        const auto line = [](const char *text) {
            char *r = elis_phone_relay_line(text);
            const QJsonObject o = QJsonDocument::fromJson(r).object();
            elis_free(r);
            return o;
        };
        const auto viewers = [](const QString &pane) {
            char *r = elis_phone_viewers(pane.toUtf8().constData());
            const QJsonObject o = QJsonDocument::fromJson(r).object();
            elis_free(r);
            return o;
        };
        QCOMPARE(line("elisctl: phone attached from 10.0.0.2 pane p1"),
                 (QJsonObject{{"kind", "viewer"}, {"attached", true}, {"paneID", "p1"}, {"ip", "10.0.0.2"}, {"emit", true}}));
        line("phone attached from - pane p1");
        QCOMPARE(line("phone leads from - pane p1"), (QJsonObject{{"kind", "lead"}, {"leading", true}, {"paneID", "p1"}, {"emit", true}}));
        QCOMPARE(viewers("p1"), (QJsonObject{{"viewers", 2}, {"lead", true}}));
        QCOMPARE(Zmx::surface({{"id", "x"}, {"kind", "left"}, {"active", true}, {"visible", true}, {"backedByZmx", true}, {"paneID", "p1"}}),
                 (QJsonObject{{"id", "x"}, {"kind", "left"}, {"active", true}, {"visible", true}, {"backedByZmx", true}, {"paneID", "p1"},
                              {"phoneViewers", 2}, {"phoneLead", true}}));
        QCOMPARE(line("phone detached from - pane p1").value("emit").toBool(), true);
        QCOMPARE(line("phone released from 10.0.0.2 pane p2").value("emit").toBool(), false); // never counted
        QCOMPARE(line("phone connected from 10.0.0.2").value("event").toString(), QStringLiteral("phone.connected"));
        QCOMPARE(line("listening on 8765").value("kind").toString(), QStringLiteral("other"));
        QCOMPARE(line("elisctl: bluetooth: off (powered off)"), (QJsonObject{{"kind", "bluetooth"}, {"value", "off"}, {"text", "Off: powered off"}}));
        QCOMPARE(line("bluetooth: advertising").value("text").toString(), QStringLiteral("Advertising"));
        char *r = elis_phone_viewers_reset();
        QCOMPARE(QJsonDocument::fromJson(r).object(), (QJsonObject{{"detached", QJsonArray{"p1"}}, {"released", QJsonArray{"p1"}}}));
        elis_free(r);
        QCOMPARE(viewers("p1"), (QJsonObject{{"viewers", 0}, {"lead", false}}));
    }

    void paneIdsPersistWithTheirSplit()
    {
        Store s;
        const QString id = s.addSession(s.addWorkspace("w"), {}, QDir::homePath());
        s.session(id)->paneId = QStringLiteral("a");
        s.session(id)->splitPaneId = QStringLiteral("b"); // left over from a closed split
        Store next;
        next.fromJson(s.toJson());
        QCOMPARE(next.session(id)->paneId, QStringLiteral("a"));
        QVERIFY(next.session(id)->splitPaneId.isEmpty());
        s.session(id)->hasSplit = true;
        next.fromJson(s.toJson());
        QCOMPARE(next.session(id)->splitPaneId, QStringLiteral("b"));
    }

    void dashboardTargetsExpandDropAndTrim()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        QStringList ids;
        for (int i = 0; i < 10; ++i)
            ids << s.addSession(ws, QStringLiteral("s%1").arg(i), {});
        s.setSplit(ids[0], true, false, "vertical"); // a hidden split still gets its cell
        QString notes, error;
        QCOMPARE(dashboardCells(s, {ids[0], ids[1] + ":RIGHT", ids[1] + ":top", ids[0] + ":left"}, false, &notes, &error),
                 (QStringList{ids[0] + ":left", ids[0] + ":right", ids[1] + ":left"}));
        QVERIFY(notes.contains("has no split"));
        dashboardCells(s, {ids[0] + ":scratch"}, false, &notes, &error);
        QCOMPARE(error, QStringLiteral("dashboard: invalid session id '%1:scratch' — use <id>, <id>:left, or <id>:right").arg(ids[0]));
        error.clear();
        QCOMPARE(dashboardCells(s, ids, false, &notes, &error).size(), 9);
        QCOMPARE(notes, QStringLiteral("dropped 2 pane(s) beyond the 9-cell limit"));
        QCOMPARE(dashboardGrid(5), (std::pair<int, int>{3, 2}));
        QCOMPARE(dashboardGrid(4), (std::pair<int, int>{2, 2}));
        QCOMPARE(dashboardFontFactor(3, 2), 0.62);
        auto err = [&](const QJsonObject &args) { return call(s, t, "dashboard", {}, args)["error"].toString(); };
        QCOMPARE(err({}), QStringLiteral("dashboard requires at least one session id"));
        QCOMPARE(err({{"mru", true}}), QStringLiteral("no recent sessions"));
        QCOMPARE(err({{"close", true}, {"mru", true}}), QStringLiteral("dashboard --close takes no ids, --mru, or font options"));
        QCOMPARE(err({{"targets", QJsonArray{ids[0]}}, {"fontSize", 10}, {"autoSize", true}}), QStringLiteral("dashboard: --font-size is mutually exclusive with --auto-size"));
        QCOMPARE(err({{"targets", QJsonArray{ids[0]}}, {"fontSize", -1}}), QStringLiteral("dashboard --font-size must be a positive number"));
        s.select(ids[2]);
        QCOMPARE(err({{"targets", QJsonArray{ids[0]}}, {"mru", true}}), QStringLiteral("dashboard --mru cannot be combined with explicit session ids"));
        QVERIFY(call(s, t, "dashboard", {}, {{"mru", true}, {"autoSize", true}})["ok"].toBool());
        QCOMPARE(t.appArgs["cells"].toArray(), (QJsonArray{ids[2] + ":left"}));
        QCOMPARE(t.appArgs["fontMode"].toString(), QStringLiteral("auto"));
    }

    void treeAndUnknownCommand()
    {
        Store s;
        FakeTerminals t;
        call(s, t, "session.new", {}, {{"name", "x"}});
        const auto tree = call(s, t, "tree")["result"]["tree"]["workspaces"].toArray();
        QCOMPARE(tree.size(), 1);
        QCOMPARE(tree[0]["sessions"][0]["name"].toString(), QStringLiteral("x"));
        QVERIFY(tree[0]["sessions"][0]["active"].toBool());
        QVERIFY(!call(s, t, "nope")["ok"].toBool());
        QCOMPARE(call(s, t, "workspace.delete", "main")["error"].toString(), QStringLiteral("cannot delete last workspace"));
        const QString w2 = call(s, t, "workspace.new", {}, {{"name", "other"}})["result"]["id"].toString();
        QVERIFY(call(s, t, "workspace.delete", "main")["ok"].toBool());
        QCOMPARE(s.workspaces.size(), 1);
        QCOMPARE(s.workspaces.first().id, w2);
        QVERIFY(s.selected.isEmpty());
    }

    void anEmptySelectionIsNoSessionSelectedEvent()
    {
        Store s;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {});
        s.select(a);
        EventSource events(s);
        QSignalSpy spy(&events, &EventSource::event);
        auto selected = [&] {
            QList<QJsonObject> out;
            for (const QList<QVariant> &e : std::as_const(spy))
                if (e.first().toJsonObject()["kind"].toString() == QLatin1String("session.selected"))
                    out << e.first().toJsonObject();
            return out;
        };
        s.selected.clear(); // as the Elis chat shows
        Q_EMIT s.selectionChanged({});
        QVERIFY(selected().isEmpty());
        s.select(a);
        QCOMPARE(selected().size(), 1);
        QCOMPARE(selected()[0]["session"].toString(), a);
        QVERIFY(!selected()[0]["payload"].toObject().contains("previous"));
        s.selected.clear();
        Q_EMIT s.selectionChanged({});
        s.select(b);
        QCOMPARE(selected().last().value("payload")["previous"].toString(), a);
    }

    void eventsReadWalksTheRing()
    {
        Store s;
        FakeTerminals t;
        EventSource events(s);
        const QJsonObject boot = call(s, t, "events.read")["result"]["events"].toObject();
        QVERIFY(boot["items"].toArray().isEmpty()); // subscribe from now
        const QString run = boot["run"].toString();
        const qint64 next = boot["next"].toInteger();
        const QString id = call(s, t, "session.new")["result"]["id"].toString();
        s.setStatus(id, "blocked");
        QJsonObject r = call(s, t, "events.read", {}, {{"run", run}, {"after", QString::number(next)}, {"kinds", QJsonArray{"status"}}});
        QCOMPARE(std::as_const(r)["result"]["events"]["items"].toArray().size(), 1);
        QCOMPARE(std::as_const(r)["result"]["events"]["items"][0]["payload"]["status"].toString(), QStringLiteral("blocked"));
        QVERIFY(call(s, t, "events.read", {}, {{"run", run.toUpper()}, {"after", QString::number(next)}})["ok"].toBool()); // Swift's uuidString
        r = call(s, t, "events.read", {}, {{"run", run}, {"after", QString::number(next)}, {"limit", 1}});
        QCOMPARE(std::as_const(r)["result"]["events"]["items"][0]["kind"].toString(), QStringLiteral("session.created"));
        QCOMPARE(std::as_const(r)["result"]["events"]["next"].toInteger(), std::as_const(r)["result"]["events"]["items"][0]["seq"].toInteger());
        QCOMPARE(call(s, t, "events.read", {}, {{"run", run}})["error"].toString(), QStringLiteral("events.read requires --run and --after together"));
        QCOMPARE(call(s, t, "events.read", {}, {{"kinds", QJsonArray{"bogus"}}})["error"].toString(), QStringLiteral("invalid event kind: bogus"));
        QCOMPARE(call(s, t, "events.read", {}, {{"limit", 0}})["error"].toString(), QStringLiteral("event limit must be between 1 and 1000"));
        QCOMPARE(call(s, t, "events.read", {}, {{"run", run}, {"after", "999999999"}})["error"].toString(),
                 QStringLiteral("event cursor is ahead of the current sequence"));
        QCOMPARE(call(s, t, "events.read", {}, {{"run", QUuid::createUuid().toString(QUuid::WithoutBraces)}, {"after", "0"}})["error"].toString(),
                 QStringLiteral("event run changed"));
    }

    void sessionTextExtents()
    {
        Store s;
        FakeTerminals t;
        const QString id = call(s, t, "session.new")["result"]["id"].toString();
        QCOMPARE(call(s, t, "session.text", id)["result"]["text"].toString(), t.screen); // the visible screen
        QCOMPARE(call(s, t, "session.text", id, {{"all", true}})["result"]["text"].toString(), t.scrollback);
        QCOMPARE(call(s, t, "session.text", id, {{"lines", 4}})["result"]["text"].toString(), QStringLiteral("old\na\nb\nc"));
        QCOMPARE(call(s, t, "session.text", id, {{"all", true}, {"lines", 1}})["error"].toString(), QStringLiteral("use either --all or --lines, not both"));
        QCOMPARE(call(s, t, "session.text", id, {{"lines", 0}})["error"].toString(), QStringLiteral("--lines must be greater than 0"));
        QCOMPARE(call(s, t, "session.text", id, {{"pane", "split"}})["error"].toString(), QStringLiteral("session has no split pane"));
        QCOMPARE(call(s, t, "session.text", id, {{"pane", "up"}})["error"].toString(), QStringLiteral("invalid pane: up"));
        QCOMPARE(call(s, t, "session.text", id, {{"pane", "top"}})["result"]["pane"].toString(), QStringLiteral("left"));
    }

    // session.transcript: ControlDispatcherTranscriptTests' cases; ElisCore's own suite covers the reader
    void transcriptRequestRoundTrips()
    {
        TranscriptFixture f;
        const QJsonObject r = f.read({{"after", "12"}, {"transcript", "abc"}, {"maxBytes", 100}}); // elisctl's offsets are text
        QVERIFY(r.value("ok").toBool());
        QCOMPARE(r["result"]["reset"].toBool(), true);
    }

    void afterAndBeforeAreExclusive()
    {
        TranscriptFixture f;
        QCOMPARE(f.error({{"after", "1"}, {"before", "2"}}), QStringLiteral("use either --after or --before, not both"));
    }

    void offsetMustBeADecimal()
    {
        TranscriptFixture f;
        QCOMPARE(f.error({{"after", "x"}}), QStringLiteral("after must be a byte offset"));
        QCOMPARE(f.error({{"before", "-1"}}), QStringLiteral("before must be a byte offset"));
    }

    void maxBytesClampsAndRejectsNonPositive()
    {
        TranscriptFixture f({QString(60, QLatin1Char('a')), QString(60, QLatin1Char('b')), QString(60, QLatin1Char('c'))});
        QCOMPARE(f.read()["result"]["items"].toArray().size(), 3);
        QCOMPARE(f.read({{"maxBytes", 1000000}})["result"]["items"].toArray().size(), 3);
        QCOMPARE(f.read({{"maxBytes", 100}})["result"]["items"].toArray().size(), 1);
        QCOMPARE(f.error({{"maxBytes", 0}}), QStringLiteral("max-bytes must be greater than 0"));
    }

    void paneAliasesResolveAsInSessionText()
    {
        TranscriptFixture f;
        f.t.panes.insert(f.id, {"p0", "p1"});
        QVERIFY(f.read({{"pane", "top"}}).value("ok").toBool());
        QVERIFY(f.read().value("ok").toBool()); // the agent's pane
        QCOMPARE(f.error({{"pane", "bottom"}}), QStringLiteral("no adapter"));
        QCOMPARE(f.error({{"pane", "bottom"}, {"paneID", "p1"}}), QStringLiteral("no adapter"));
        QVERIFY(f.read({{"pane", "bottom"}, {"paneID", "p0"}}).value("ok").toBool()); // a token that resolves wins
        QCOMPARE(f.error({{"paneID", "zz"}}), QStringLiteral("unknown pane id: zz"));
        QCOMPARE(f.error({{"pane", "x"}}), QStringLiteral("invalid pane: x"));
    }

    void scratchPaneIsRefused()
    {
        TranscriptFixture f;
        QCOMPARE(f.error({{"pane", "scratch"}}), QStringLiteral("session.transcript reads --pane left or right"));
    }

    void lookupRefusalPassesThrough()
    {
        TranscriptFixture f;
        f.s.setAgent(f.id, QStringLiteral("codex"));
        QCOMPARE(f.read(), (QJsonObject{{"ok", false}, {"error", "no adapter"}}));
        f.s.setAgent(f.id, QStringLiteral("claude"));
        f.s.setAgentSessionId(f.id, QString());
        QCOMPARE(f.error({}), QStringLiteral("no adapter"));
        QCOMPARE(dispatch(f.s, f.t, {{"cmd", "session.transcript"}, {"target", "nope"}}).value("ok").toBool(), false);
    }

    void antigravityReadsItsConversation()
    {
        TranscriptFixture f;
        const QByteArray home = qgetenv("HOME");
        qputenv("HOME", f.root.path().toUtf8());
        const QString log = f.root.filePath(".gemini/antigravity-cli/brain/a1/.system_generated/logs/transcript_full.jsonl");
        QVERIFY(QDir().mkpath(QFileInfo(log).path()));
        QFile file(log);
        QVERIFY(file.open(QIODevice::WriteOnly));
        file.write(R"({"step_index":0,"source":"USER_EXPLICIT","type":"USER_INPUT","status":"DONE","created_at":"T","content":"<USER_REQUEST>\nhi agy\n</USER_REQUEST>"})"
                   "\n");
        file.close();
        f.s.setAgent(f.id, QStringLiteral("antigravity"));
        f.s.setAgentSessionId(f.id, QStringLiteral("a1"));
        const QJsonObject r = f.read();
        qputenv("HOME", home);
        QCOMPARE(r["result"]["transcript"].toString(), QStringLiteral("a1"));
        QCOMPARE(r["result"]["items"][0]["text"].toString(), QStringLiteral("hi agy"));
        f.s.setAgentSessionId(f.id, QString()); // agy before its first prompt
        QCOMPARE(f.error({}), QStringLiteral("transcript not found"));
    }

    void readerRunsOffTheMainThread()
    {
        TranscriptFixture f;
        QVERIFY(f.read().value("ok").toBool());
        QCOMPARE(dispatch(f.s, f.t, {{"cmd", "session.transcript"}, {"target", f.id}}), (QJsonObject{{"deferred", true}}));
        QVERIFY(takeDeferred());
        QVERIFY(!takeDeferred());
    }

    void missingFileIsTranscriptNotFound()
    {
        TranscriptFixture f;
        QVERIFY(QFile::remove(f.path()));
        QCOMPARE(f.read(), (QJsonObject{{"ok", false}, {"error", "transcript not found"}}));
    }

    void heldTranscriptIsOnlyCompared()
    {
        TranscriptFixture f;
        f.write(QStringLiteral("projects/x.jsonl"), {"decoy"}, QStringLiteral("d"));
        const QJsonObject result = f.read({{"after", "0"}, {"transcript", "../x"}})["result"].toObject();
        QCOMPARE(result["reset"].toBool(), true);
        QCOMPARE(result["items"].toArray().size(), 1);
        QCOMPARE(result["items"][0]["text"].toString(), QStringLiteral("hello"));
    }

    void pageFieldsLandFlatOnResult()
    {
        TranscriptFixture f;
        const QJsonObject result = f.read()["result"].toObject();
        const qint64 size = QFileInfo(f.path()).size();
        QCOMPARE(result["transcript"].toString(), QStringLiteral("c1"));
        QCOMPARE(result["size"].toInteger(), size);
        QCOMPARE(result["start"].toInteger(), 0);
        QCOMPARE(result["next"].toInteger(), size);
        QCOMPARE(result["items"].toArray().size(), 1);
        QCOMPARE(result["items"][0]["uuid"].toString(), QStringLiteral("u1"));
        QCOMPARE(result["items"][0]["text"].toString(), QStringLiteral("hello"));
        QVERIFY(result["meta"].isObject());
        QVERIFY(!result.contains("reset"));
        QVERIFY(!result.contains("skipped"));
    }

    void claudeHomeHonorsAbsoluteConfigDir()
    {
        QCOMPARE(claudeHome("/x", "/h"), QStringLiteral("/x"));
        QCOMPARE(claudeHome("rel", "/h"), QStringLiteral("/h/.claude"));
        QCOMPARE(claudeHome({}, "/h"), QStringLiteral("/h/.claude"));
    }

    // the read-back: the tree names the transcript the command reads
    void treeNamesTheTranscript()
    {
        TranscriptFixture f;
        const QJsonObject node = call(f.s, f.t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0].toObject();
        QCOMPARE(node["agent"].toString(), QStringLiteral("claude"));
        QCOMPARE(node["agentSessionId"].toString(), QStringLiteral("c1"));
        QCOMPARE(node["agentPane"].toString(), QStringLiteral("left"));
        f.s.setAgent(f.id, QString());
        const QJsonObject gone = call(f.s, f.t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0].toObject();
        QVERIFY(!gone.contains("agentPane"));
        QCOMPARE(gone["agentSessionId"].toString(), QStringLiteral("c1")); // the id outlives claude
    }

    // the bridge's main-actor calls hold on the process main thread under the static-stdlib build
    void assistantAskRoundTripsOnTheMainThread()
    {
        QCOMPARE(QThread::currentThread(), qApp->thread());
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        const QJsonObject step = AssistantBridge::run({{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "hi"}}}}, QJsonArray{},
                                                      QJsonValue::Null);
        const QJsonObject entry = step["reply"]["result"]["assistant"]["entries"][0].toObject();
        QVERIFY(step["reply"]["ok"].toBool());
        QCOMPARE(entry["kind"].toString(), QStringLiteral("user"));
        QCOMPARE(step["effects"].toArray(), (QJsonArray{QJsonObject{{"type", "input"}, {"entry", entry}, {"streamText", "hi"}}}));
        QVERIFY(QFile::exists(dir.filePath("assistant/chat.jsonl")));
        QCOMPARE(AssistantBridge::run({{"cmd", "tree"}}, QJsonArray{}, QJsonValue::Null).value("reply")["ok"].toBool(), false);
        QCOMPARE(AssistantBridge::run({{"cmd", "assistant.ask"}}, QJsonValue::Null, QJsonValue::Null).value("reply")["error"].toString(),
                 QStringLiteral("assistant.ask is not supported on this platform"));
    }

    static QJsonArray assistantPeers()
    {
        auto peer = [](const char *id, const char *name, const char *status) {
            return QJsonObject{{"sessionID", id},  {"window", "w1"},     {"workspaceID", "ws1"}, {"workspaceName", "elis"},
                               {"name", name},     {"agent", "claude"},  {"status", status}};
        };
        return {peer("a1b2c3d4e5f6", "claude one", "idle"), peer("0123456789ab", "claude two", "idle")};
    }

    void assistantSendPlansThenFinishesWithOneFailure()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        const QJsonObject plan = AssistantBridge::run({{"cmd", "assistant.send"}, {"args", QJsonObject{{"text", "run tests"}, {"recipients", QJsonArray{"@all"}}}}},
                                                      assistantPeers(), QJsonValue::Null)["plan"].toObject();
        QCOMPARE(plan["targets"].toArray().size(), 2);
        QCOMPARE(plan["body"].toString(), QStringLiteral("run tests"));

        const QJsonObject step = AssistantBridge::finishSend(plan, {{"a1b2c3d4e5f6", "pane gone"}});
        const QJsonObject result = step["reply"]["result"]["assistant"].toObject();
        QCOMPARE(result["deliveredIDs"].toArray(), (QJsonArray{"0123456789ab"}));
        QCOMPARE(result["skipped"].toArray(), (QJsonArray{QJsonObject{{"handle", "claude-one"}, {"reason", "failed: pane gone"}}}));
        QCOMPARE(step["effects"][0]["type"].toString(), QStringLiteral("sent"));
        QCOMPARE(step["effects"][0]["entry"]["to"].toArray(), (QJsonArray{"0123456789ab"}));
        QCOMPARE(AssistantBridge::finishSend({{"line", 1}}, {}).value("reply")["ok"].toBool(), false);
        const QJsonObject tree{{"workspaces", QJsonArray{QJsonObject{{"id", "ws1"}, {"sessions", QJsonArray{QJsonObject{{"id", "a1b2c3d4e5f6"}},
                                                                                                         QJsonObject{{"id", "0123456789ab"}}}}}}}};
        const QJsonArray sessions = AssistantBridge::stamp(tree, assistantPeers(), QJsonArray{}).value("workspaces")[0]["sessions"].toArray();
        QCOMPARE(sessions[0]["assistantMark"].toString(), QStringLiteral("not-delivered"));
        QCOMPARE(sessions[1]["assistantMark"].toString(), QStringLiteral("waiting"));
    }

    void assistantProviderAndShowEffects()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        const QJsonObject provider = AssistantBridge::run({{"cmd", "assistant.provider"}, {"args", QJsonObject{{"provider", "claude"}}}},
                                                          QJsonValue::Null, QJsonArray{"terminal", "claude"});
        QCOMPARE(provider["effects"].toArray(), (QJsonArray{QJsonObject{{"type", "providerChanged"}, {"provider", "claude"}}}));
        const QJsonObject show = AssistantBridge::run({{"cmd", "assistant.show"}}, QJsonValue::Null, QJsonValue::Null);
        QVERIFY(show["reply"]["ok"].toBool());
        QCOMPARE(show["effects"].toArray(), (QJsonArray{QJsonObject{{"type", "show"}}}));
    }

    void assistantStampAddsHandlesAndKeepsTheTree()
    {
        Store s;
        FakeTerminals t;
        const QString w = s.addWorkspace("elis"), a = s.addSession(w, "claude one", {});
        const QJsonObject tree = call(s, t, "tree")["result"]["tree"].toObject();
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        const QJsonArray peers{QJsonObject{{"sessionID", a}, {"window", "w1"}, {"workspaceID", w}, {"workspaceName", "elis"}, {"name", "claude one"}}};

        QJsonObject stamped = AssistantBridge::stamp(tree, peers, QJsonArray{"terminal", "claude"});
        QCOMPARE(stamped["assistant"].toObject(), (QJsonObject{{"providers", QJsonArray{"claude"}}, {"running", false}, {"unread", 0}}));
        QJsonObject workspace = stamped["workspaces"][0].toObject();
        QJsonObject session = workspace["sessions"][0].toObject();
        QCOMPARE(workspace.take("handle").toString(), QStringLiteral("elis"));
        QCOMPARE(session.take("handle").toString(), QStringLiteral("claude-one"));
        workspace["sessions"] = QJsonArray{session};
        stamped["workspaces"] = QJsonArray{workspace};
        stamped.remove("assistant");
        QCOMPARE(stamped, tree);
        QCOMPARE(AssistantBridge::stamp(tree, QJsonValue::Null, QJsonValue::Null), tree);
    }

    void assistantDecodesEachProviderFixture_data()
    {
        QTest::addColumn<QString>("provider");
        QTest::addColumn<QStringList>("events");
        const QStringList once{"conversation", "pong", "end", "ping", "end"}, each{"conversation", "pong", "end", "conversation", "ping", "end"};
        QTest::newRow("claude") << "claude" << once;
        QTest::newRow("antigravity") << "antigravity" << once;
        QTest::newRow("codex") << "codex" << each;
        QTest::newRow("opencode") << "opencode" << each;
    }

    void assistantDecodesEachProviderFixture()
    {
        QFETCH(QString, provider);
        QFETCH(QStringList, events);
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        QFile f(QDir(ELIS_SOURCE_ASSISTANT_FIXTURES).filePath(provider + ".jsonl"));
        QVERIFY(f.open(QIODevice::ReadOnly));
        QStringList seen;
        QString conversation;
        for (const QByteArray &line : f.readAll().split('\n'))
            for (const QJsonValue &e : AssistantBridge::decode(provider, QString::fromUtf8(line)).toArray()) {
                if (e.toObject().contains("conversation"))
                    conversation = e["conversation"].toString();
                seen << (e.toObject().contains("conversation") ? QStringLiteral("conversation")
                         : e.toObject().contains("turnEnded")  ? QStringLiteral("end")
                                                               : e["text"].toString());
                QVERIFY(!e.toObject().contains("error"));
            }
        QCOMPARE(seen, events);
        const QJsonObject launch = AssistantBridge::launch(provider, assistantPeers());
        if (provider == QLatin1String("claude"))
            QCOMPARE(launch["argv"].toArray().last().toString(), conversation);
        if (provider == QLatin1String("codex"))
            QCOMPARE(AssistantBridge::turnArgv(provider, "hi", assistantPeers()).toVariant().toStringList().mid(2, 2), (QStringList{"resume", "--json"}));
    }

    void assistantLaunchCarriesThePromptAndStreamFraming()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        const QJsonObject claude = AssistantBridge::launch("claude", assistantPeers());
        const QStringList argv = claude["argv"].toVariant().toStringList();
        QCOMPARE(claude["mode"].toString(), QStringLiteral("stream"));
        QVERIFY(argv.join(' ').contains("--input-format stream-json"));
        QVERIFY(argv[argv.indexOf("--append-system-prompt") + 1].contains("claude-one | elis | claude | idle | a1b2c3d4e5f6"));
        QCOMPARE(AssistantBridge::launch("codex", assistantPeers())["mode"].toString(), QStringLiteral("perInput"));
        QVERIFY(AssistantBridge::turnArgv("codex", "hi", assistantPeers()).toVariant().toStringList().last().endsWith("\n\nhi"));
        QCOMPARE(AssistantBridge::turnArgv("claude", "hi", assistantPeers()), QJsonValue(QJsonArray{}));
        QCOMPARE(AssistantBridge::decode("claude", R"({"type":"result","is_error":true,"errors":["boom"]})"),
                 QJsonValue(QJsonArray{QJsonObject{{"turnEnded", true}, {"error", "boom"}}}));
        const QJsonObject line = QJsonDocument::fromJson(AssistantBridge::encode("claude", "a\nb").toUtf8()).object();
        QCOMPARE(line["message"]["content"][0]["text"].toString(), QStringLiteral("a\nb"));
    }

    // only JSON null means "cannot list"; anything else that does not decode is refused, never read as absent
    void assistantRefusesMalformedInput()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        const QJsonObject ask{{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "hi"}}}};
        auto runError = [&](const QJsonValue &peers, const QJsonValue &providers) {
            return AssistantBridge::run(ask, peers, providers).value("reply")["error"].toString();
        };
        QCOMPARE(runError(QJsonArray{QJsonObject{{"sessionID", "x"}}}, QJsonValue::Null), QStringLiteral("invalid peers"));
        QCOMPARE(runError(QJsonObject{}, QJsonValue::Null), QStringLiteral("invalid peers"));
        QCOMPARE(runError(QJsonValue("x"), QJsonValue::Null), QStringLiteral("invalid peers"));
        QCOMPARE(runError(QJsonArray{}, QJsonValue(true)), QStringLiteral("invalid providers"));

        const QJsonObject plan = AssistantBridge::run({{"cmd", "assistant.send"}, {"args", QJsonObject{{"text", "go"}, {"recipients", QJsonArray{"@all"}}}}},
                                                      assistantPeers(), QJsonValue::Null)["plan"].toObject();
        QCOMPARE(AssistantBridge::finishSend(plan, {{"a1b2c3d4e5f6", 1}}).value("reply")["error"].toString(), QStringLiteral("invalid failures"));

        const QJsonObject tree{{"workspaces", QJsonArray{}}};
        QCOMPARE(AssistantBridge::stamp(tree, QJsonArray{QJsonObject{{"name", "x"}}}, QJsonValue::Null), (QJsonObject{{"error", "invalid peers"}}));
        QCOMPARE(AssistantBridge::stamp(tree, QJsonArray{}, QJsonValue(1)), (QJsonObject{{"error", "invalid providers"}}));

        const QJsonArray badPeers{QJsonObject{{"sessionID", "x"}}};
        QCOMPARE(AssistantBridge::launch("claude", badPeers), (QJsonObject{{"error", "invalid peers"}}));
        QCOMPARE(AssistantBridge::turnArgv("codex", "hi", badPeers), QJsonValue(QJsonObject{{"error", "invalid peers"}}));
        for (const char *name : {"terminal", "nope"}) {
            const QJsonObject unknown{{"error", QStringLiteral("unknown provider %1").arg(name)}};
            QCOMPARE(AssistantBridge::launch(name, {}), unknown);
            QCOMPARE(AssistantBridge::turnArgv(name, "hi", {}), QJsonValue(unknown));
            QCOMPARE(AssistantBridge::decode(name, R"({"type":"turn.completed"})"), QJsonValue(unknown));
            QCOMPARE(AssistantBridge::encode(name, "hi"), QString());
        }
    }

    void assistantTurnStateAndEntries()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        auto running = [] { return AssistantBridge::stamp({{"workspaces", QJsonArray{}}}, QJsonArray{}, QJsonArray{}).value("assistant")["running"].toBool(); };
        AssistantBridge::run({{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "first"}}}}, QJsonArray{}, QJsonValue::Null);
        QVERIFY(running());
        AssistantBridge::turnEnded();
        QVERIFY(!running());
        QCOMPARE(AssistantBridge::appendAssistant("answer")["kind"].toString(), QStringLiteral("assistant"));
        AssistantBridge::run({{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "second"}}}}, QJsonArray{}, QJsonValue::Null);
        const QJsonObject failed = AssistantBridge::providerFailed("claude exited");
        QCOMPARE(failed["kind"].toString(), QStringLiteral("error"));
        QCOMPARE(failed["text"].toString(), QStringLiteral("claude exited"));
        QVERIFY(!running());
        QCOMPARE(AssistantBridge::recap(), QStringLiteral("Earlier messages in this chat, oldest first:\nuser: first\nassistant: answer\n"
                                                          "user: second\nerror: claude exited"));

        AssistantBridge::run({{"cmd", "assistant.reply"}, {"target", "a1b2c3d4e5f6"}, {"args", QJsonObject{{"text", "done"}}}}, assistantPeers(),
                             QJsonValue::Null);
        auto unread = [] { return AssistantBridge::stamp({{"workspaces", QJsonArray{}}}, QJsonArray{}, QJsonArray{}).value("assistant")["unread"].toInt(); };
        QCOMPARE(unread(), 1);
        AssistantBridge::markSeen();
        QCOMPARE(unread(), 0);
    }

    void assistantAskEmitsAMessageAndFeedsTheSink()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        Store s;
        FakeTerminals t;
        FakeSink sink;
        const QJsonObject r = Assistant::dispatch({{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "hi"}}}}, one(s, t), {}, &sink);
        QVERIFY(r["ok"].toBool());
        QCOMPARE(r["result"]["assistant"]["entries"][0]["kind"].toString(), QStringLiteral("user"));
        QCOMPARE(sink.inputs, QStringList{"hi"});
        QCOMPARE(t.events.size(), 1);
        QCOMPARE(t.events[0]["kind"].toString(), QStringLiteral("assistant.message"));
        QCOMPARE(t.events[0]["payload"].toObject(), (QJsonObject{{"kind", "user"}, {"text", "hi"}}));
        QVERIFY(Assistant::dispatch({{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "no sink"}}}}, one(s, t), {}, nullptr)["ok"].toBool());
        QCOMPARE(t.events.size(), 3);
        QCOMPARE(t.events[1].value("payload")["text"].toString(), QStringLiteral("no sink"));
        QCOMPARE(t.events[2]["payload"].toObject(), (QJsonObject{{"kind", "error"}, {"text", "no assistant provider is running"}}));
        QVERIFY(!Assistant::stamp(call(s, t, "tree"), one(s, t), {}).value("result")["tree"]["assistant"]["running"].toBool());
    }

    void assistantClearEmptiesTheChatTellsTheSinkAndEmits()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        Store s;
        FakeTerminals t;
        FakeSink sink;
        Assistant::dispatch({{"cmd", "assistant.ask"}, {"args", QJsonObject{{"text", "hi"}}}}, one(s, t), {}, &sink);
        QVERIFY(Assistant::dispatch({{"cmd", "assistant.clear"}}, one(s, t), {}, &sink)["ok"].toBool());
        QCOMPARE(sink.clears, 1);
        QCOMPARE(t.events.last()["kind"].toString(), QStringLiteral("assistant.cleared"));
        QVERIFY(Assistant::dispatch({{"cmd", "assistant.read"}}, one(s, t), {}, &sink).value("result")["assistant"]["entries"].toArray().isEmpty());
        QVERIFY(!Assistant::stamp(call(s, t, "tree"), one(s, t), {}).value("result")["tree"]["assistant"]["running"].toBool());
    }

    void assistantSendTypesIntoAgentSessionsOnly()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        Store s;
        FakeTerminals t;
        const QString w = s.addWorkspace("elis");
        const QString agent = s.addSession(w, "alpha", {}), shell = s.addSession(w, "shell", {}), blocked = s.addSession(w, "beta", {}),
                      gone = s.addSession(w, "gamma", {}), right = s.addSession(w, "delta", {});
        for (const QString &id : {agent, blocked, gone})
            s.setAgent(id, QStringLiteral("claude"));
        s.setStatus(blocked, "blocked");
        s.setSplit(right, true, true, "vertical");
        s.setAgent(right, QStringLiteral("claude"), QStringLiteral("right"));
        t.refuseType = gone;
        const QJsonObject r = Assistant::dispatch({{"cmd", "assistant.send"}, {"args", QJsonObject{{"text", "run tests"}, {"recipients", QJsonArray{"@all"}}}}},
                                                  one(s, t), {}, nullptr);
        QVERIFY(r["ok"].toBool());
        QCOMPARE(t.typedTo, (QStringList{agent, right}));
        QCOMPARE(t.typedPane, QStringLiteral("right"));
        QVERIFY(t.typed.startsWith("[Elis] run tests") && t.typed.endsWith("\n"));
        const QJsonObject result = r["result"]["assistant"].toObject();
        QCOMPARE(result["delivered"].toArray(), (QJsonArray{"alpha", "delta"}));
        QCOMPARE(result["deliveredIDs"].toArray(), (QJsonArray{agent, right}));
        QCOMPARE(result["skipped"].toArray(), (QJsonArray{QJsonObject{{"handle", "beta"}, {"reason", "blocked"}},
                                                          QJsonObject{{"handle", "gamma"}, {"reason", "failed: pane gone"}}}));
        QCOMPARE(t.events.last()["payload"].toObject(), (QJsonObject{{"kind", "sent"}, {"text", "run tests"}}));
        QCOMPARE(Assistant::dispatch({{"cmd", "assistant.send"}, {"args", QJsonObject{{"text", "x"}, {"recipients", QJsonArray{"@shell"}}}}}, one(s, t), {},
                                     nullptr).value("result")["assistant"]["deliveredIDs"],
                 QJsonValue(QJsonArray{shell})); // an explicit tag reaches a plain shell
    }

    void assistantReplyComesFromASession()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        Store s, other;
        FakeTerminals t, u;
        const QString a = s.addSession(s.addWorkspace("elis"), "alpha", {});
        const QString b = other.addSession(other.addWorkspace("docs"), "alpha", {});
        FakeSink sink;
        const QList<Assistant::Window> windows{Assistant::Window{"w1", &s, &t}, Assistant::Window{"w2", &other, &u}};
        const QJsonObject r = Assistant::dispatch({{"cmd", "assistant.reply"}, {"target", b}, {"args", QJsonObject{{"text", "done"}}}}, windows, {}, &sink);
        QVERIFY(r["ok"].toBool());
        QCOMPARE(sink.inputs, QStringList{QStringLiteral("[reply from @alpha-2 %1] done").arg(b)});
        QVERIFY(t.events.isEmpty());
        QCOMPARE(u.events.size(), 1); // through the window holding the sender
        QCOMPARE(u.events[0]["session"].toString(), b);
        QCOMPARE(u.events[0]["payload"].toObject(), (QJsonObject{{"kind", "reply"}, {"from", b}, {"handle", "alpha-2"}, {"text", "done"}}));
        QCOMPARE(Assistant::dispatch({{"cmd", "assistant.reply"}, {"target", "nope"}, {"args", QJsonObject{{"text", "x"}}}}, windows, {}, &sink)["error"].toString(),
                 QStringLiteral("assistant.reply: unknown session nope"));
        Q_UNUSED(a);
    }

    void assistantProviderAndShowThroughTheHost()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        Store s;
        FakeTerminals t;
        FakeSink sink;
        const QJsonObject r = Assistant::dispatch({{"cmd", "assistant.provider"}, {"args", QJsonObject{{"provider", "codex"}}}}, one(s, t),
                                                  {"claude", "codex"}, &sink);
        QCOMPARE(r["result"]["assistant"]["providers"].toArray(), (QJsonArray{"claude", "codex"}));
        QCOMPARE(sink.providers, QStringList{"codex"});
        const QString a = s.addSession(s.addWorkspace("elis"), "alpha", {});
        Assistant::dispatch({{"cmd", "assistant.reply"}, {"target", a}, {"args", QJsonObject{{"text", "done"}}}}, one(s, t), {}, &sink);
        auto unread = [&] { return Assistant::stamp(call(s, t, "tree"), one(s, t), {}).value("result")["tree"]["assistant"]["unread"].toInt(); };
        const QJsonObject refused = Assistant::dispatch({{"cmd", "assistant.show"}, {"args", QJsonObject{{"window", "w9"}}}}, one(s, t), {}, &sink,
                                                        [](const QString &window) { return QStringLiteral("no such window: ") + window; });
        QCOMPARE(refused["error"].toString(), QStringLiteral("no such window: w9"));
        QCOMPARE(unread(), 1);
        QVERIFY(Assistant::dispatch({{"cmd", "assistant.show"}}, one(s, t), {}, &sink, [](const QString &) { return QString(); })["ok"].toBool());
        QCOMPARE(unread(), 0);
    }

    void assistantStampsTheTreeWithAppWideHandles()
    {
        QTemporaryDir dir;
        AssistantBridge::open(dir.path());
        Store s, other;
        FakeTerminals t, u;
        const QString w = s.addWorkspace("Міграція Linux"), a = s.addSession(w, "alpha", {});
        const QString b = other.addSession(other.addWorkspace("docs"), "alpha", {});
        const QList<Assistant::Window> windows{Assistant::Window{"w1", &s, &t}, Assistant::Window{"w2", &other, &u}};
        const QJsonObject tree = Assistant::stamp(call(other, u, "tree"), windows, {"claude"}).value("result")["tree"].toObject();
        QCOMPARE(tree["workspaces"][0]["handle"].toString(), QStringLiteral("docs"));
        QCOMPARE(tree["workspaces"][0]["sessions"][0]["id"].toString(), b);
        QCOMPARE(tree["workspaces"][0]["sessions"][0]["handle"].toString(), QStringLiteral("alpha-2"));
        QCOMPARE(tree["assistant"].toObject(), (QJsonObject{{"providers", QJsonArray{"claude"}}, {"running", false}, {"unread", 0}}));
        QVERIFY(tree.contains("sidebarMode"));
        QCOMPARE(Assistant::stamp(call(s, t, "tree"), windows, {}).value("result")["tree"]["workspaces"][0]["handle"].toString(), QStringLiteral("mihr-linux"));
        const QJsonObject failed{{"ok", false}, {"error", "x"}};
        QCOMPARE(Assistant::stamp(failed, windows, {}), failed);
        const QJsonObject unencodable{{"ok", true}, {"result", QJsonObject{{"tree", QJsonObject{{"bad", QString(QChar(0xD800))}}}}}};
        QCOMPARE(Assistant::stamp(unencodable, windows, {}), unencodable); // a stamp error keeps the tree
        Q_UNUSED(a);
    }

    void typedTextSendsItsFinalReturnApart_data()
    {
        QTest::addColumn<QString>("text");
        QTest::addColumn<QString>("head");
        QTest::addColumn<bool>("paced");
        QTest::newRow("line") << "hello\n" << "hello" << true;
        QTest::newRow("crlf") << "hello\r\n" << "hello" << true;
        QTest::newRow("cr") << "hello\r" << "hello" << true;
        QTest::newRow("two lines") << "a\nb\n" << "a\nb" << true;
        QTest::newRow("blank line kept") << "a\n\n" << "a\n" << true;
        QTest::newRow("no ending") << "a\nb" << "a\nb" << false;
        QTest::newRow("returns only") << "\n\n" << "\n\n" << false;
    }

    void typedTextSendsItsFinalReturnApart()
    {
        QFETCH(QString, text);
        QFETCH(QString, head);
        QFETCH(bool, paced);
        QString out;
        QCOMPARE(Zmx::pacedReturn(text, &out) > 0, paced);
        QCOMPARE(out, head);
    }

    void ciIsReadBackWhileSetAndNoneOutsideGit()
    {
        Store s;
        FakeTerminals t;
        const QString w = s.addWorkspace("w"), a = s.addSession(w, "a", {});
        QSignalSpy changed(&s, &Store::changed);
        const QJsonObject ci{{"branch", "main"}, {"sha", "abc"}, {"runs", QJsonArray{QJsonObject{{"workflow", "build"}, {"state", "passed"}, {"url", "u"}}}}};
        s.setCi(a, ci, {{QStringLiteral("✓ build"), false, false, false, false, QStringLiteral("green")}});
        QCOMPARE(call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0]["ci"].toObject(), ci);
        s.setCi(a, ci, s.session(a)->infoSpans);
        QCOMPARE(changed.count(), 1); // an unchanged status emits nothing
        s.setCi(a, {}, {});
        QVERIFY(!call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0].toObject().contains("ci"));
        QVERIFY(s.session(a)->infoSpans.isEmpty());

        QTemporaryDir plain;
        const QList<CiStatus> none = ciStatuses({plain.path(), QStringLiteral("relative")});
        QCOMPARE(none.size(), 2);
        QVERIFY(none[0].ci.isEmpty() && none[0].spans.isEmpty() && none[1].ci.isEmpty());
    }

    void contextFlagCollapseAndWorkspaceGo()
    {
        Store s;
        FakeTerminals t;
        const QString a = s.addWorkspace("a"), b = s.addWorkspace("b");
        const QString a1 = s.addSession(a, "a1", {}), a2 = s.addSession(a, "a2", {}), b1 = s.addSession(b, "b1", {});
        s.select(a1);
        QCOMPARE(call(s, t, "session.context", a1, {{"mode", "set"}, {"text", "  PR #12  "}})["ok"].toBool(), true);
        QCOMPARE(call(s, t, "tree")["result"]["tree"]["workspaces"][0]["sessions"][0]["context"].toString(), QStringLiteral("PR #12"));
        QCOMPARE(call(s, t, "session.context", a1, {{"mode", "set"}, {"text", "a\nb"}})["error"].toString(),
                 QStringLiteral("context must not contain control characters or line breaks"));
        QCOMPARE(call(s, t, "session.context", a1, {{"mode", "set"}, {"text", "   "}})["error"].toString(),
                 QStringLiteral("context must not be empty (use --clear to remove it)"));
        QCOMPARE(call(s, t, "session.context", a1, {{"mode", "clear"}, {"text", "x"}})["error"].toString(), QStringLiteral("session.context clear takes no text"));
        QCOMPARE(call(s, t, "session.context", a1, {})["error"].toString(), QStringLiteral("invalid context mode:  (set|clear)"));
        QVERIFY(call(s, t, "session.context", a1, {{"mode", "clear"}})["ok"].toBool());
        QVERIFY(s.session(a1)->context.isEmpty());

        QVERIFY(call(s, t, "workspace.flag", a)["ok"].toBool());
        QVERIFY(s.session(a1)->flagged && s.session(a2)->flagged);
        QVERIFY(call(s, t, "workspace.flag", a)["ok"].toBool()); // all flagged: toggle unflags
        QVERIFY(!s.session(a1)->flagged);
        QCOMPARE(call(s, t, "workspace.flag", a, {{"mode", "maybe"}})["error"].toString(), QStringLiteral("invalid workspace flag mode: maybe"));

        QVERIFY(call(s, t, "workspace.collapse", b)["ok"].toBool());
        QVERIFY(call(s, t, "tree")["result"]["tree"]["workspaces"][1]["collapsed"].toBool());
        QVERIFY(call(s, t, "workspace.expand", b)["ok"].toBool());
        QVERIFY(!call(s, t, "tree")["result"]["tree"]["workspaces"][1].toObject().contains("collapsed"));
        QCOMPARE(call(s, t, "session.collapse", a2)["error"].toString(), QStringLiteral("session has no companions"));
        s.addCompanion(a1, {}, {});
        QVERIFY(call(s, t, "session.collapse", a1)["ok"].toBool());
        QVERIFY(call(s, t, "session.get", a1)["result"]["session"]["collapsed"].toBool());

        QCOMPARE(call(s, t, "workspace.go", {}, {{"to", "next"}})["result"]["id"].toString(), b);
        QCOMPARE(s.selected, b1);
        QCOMPARE(call(s, t, "workspace.go", {}, {{"to", "next"}})["result"]["id"].toString(), a); // wraps
        QCOMPARE(call(s, t, "workspace.go", {}, {{"to", "up"}})["error"].toString(), QStringLiteral("workspace.go requires --to next|prev"));
        s.flaggedView = true;
        QCOMPARE(call(s, t, "workspace.go", {}, {{"to", "prev"}})["error"].toString(), QStringLiteral("no other workspace to navigate to"));
    }

    void sidebarResizeRecentAndCompanions()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w"), other = s.addWorkspace("o");
        const QString id = s.addSession(ws, "one", "/tmp");
        s.select(id);
        QCOMPARE(call(s, t, "sidebar.mode", {}, {{"mode", "flagged"}})["result"]["sidebarMode"].toString(), QStringLiteral("flagged"));
        QVERIFY(s.flaggedView);
        QVERIFY(call(s, t, "sidebar.mode")["ok"].toBool()); // toggle
        QVERIFY(!s.flaggedView);
        QCOMPARE(call(s, t, "sidebar.flagged-layout")["result"]["text"].toString(), QStringLiteral("tree"));
        QCOMPARE(call(s, t, "tree")["result"]["tree"]["sidebarFlaggedLayout"].toString(), QStringLiteral("tree"));
        QCOMPARE(call(s, t, "sidebar.flagged-layout", {}, {{"mode", "x"}})["error"].toString(), QStringLiteral("invalid flagged layout: x"));
        QVERIFY(call(s, t, "sidebar.collapse")["ok"].toBool());
        QVERIFY(s.collapsed.contains(other) && !s.collapsed.contains(ws)); // the current workspace stays open
        QVERIFY(call(s, t, "sidebar.expand")["ok"].toBool());
        QVERIFY(s.collapsed.isEmpty());

        QCOMPARE(call(s, t, "session.resize", id, {{"ratio", 0.3}})["error"].toString(), QStringLiteral("session has no split"));
        s.setSplit(id, true, true, "vertical");
        QCOMPARE(call(s, t, "session.resize", id, {{"ratio", 0.99}})["result"]["ratio"].toDouble(), 0.95);
        QCOMPARE(call(s, t, "session.resize", id, {{"ratioDelta", -0.25}})["result"]["ratio"].toDouble(), 0.70);
        QCOMPARE(call(s, t, "session.resize", id)["error"].toString(), QStringLiteral("session.resize requires --split-ratio, --grow-left, or --grow-right"));

        QCOMPARE(call(s, t, "session.companion.new", id, {{"workspace", other}})["error"].toString(),
                 QStringLiteral("a companion takes no workspace or placement: it lands under its parent"));
        QCOMPARE(call(s, t, "session.companion.new", id, {{"wait", true}})["error"].toString(), QStringLiteral("--wait requires --command"));
        const QJsonObject c = call(s, t, "session.companion.new", id, {{"noSelect", true}})["result"].toObject();
        QCOMPARE(c["parent"].toString(), id);

        QVERIFY(call(s, t, "session.close", c["id"].toString())["ok"].toBool());
        const QJsonArray recent = call(s, t, "recent.list")["result"]["recent"].toArray();
        QCOMPARE(recent.size(), 1);
        QCOMPARE(recent[0]["id"].toString(), c["id"].toString());
        QCOMPARE(call(s, t, "recent.list", "x")["error"].toString(), QStringLiteral("recent.list takes no target or --window"));
        QCOMPARE(call(s, t, "recent.open", "zzz")["error"].toString(), QStringLiteral("no such recent item: zzz"));
        QVERIFY(call(s, t, "recent.open", c["id"].toString().left(6))["ok"].toBool());
        QVERIFY(call(s, t, "recent.list")["result"]["recent"].toArray().isEmpty());
        QCOMPARE(call(s, t, "recent.open")["error"].toString(), QStringLiteral("no recently closed items"));
        QVERIFY(call(s, t, "recent.clear")["ok"].toBool());

        QCOMPARE(call(s, t, "notify", id, {{"title", "t"}})["error"].toString(), QStringLiteral("notify requires a body"));
    }

    void batchCloseAndMove()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w"), other = s.addWorkspace("o");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {}), c = s.addSession(ws, "c", {});
        QCOMPARE(call(s, t, "session.move", a, {{"targets", QJsonArray{a, b}}, {"workspace", other}})["result"]["affected"].toInt(), 2);
        QCOMPARE(s.workspace(other)->sessions.size(), 2);
        const QJsonObject r = call(s, t, "session.close", a, {{"targets", QJsonArray{a, c}}})["result"].toObject();
        QCOMPARE(r["affected"].toInt(), 2);
        QVERIFY(!s.session(a) && !s.session(c) && s.session(b));
        QCOMPARE(call(s, t, "session.close", b, {{"targets", QJsonArray{}}})["error"].toString(), QStringLiteral("session.close requires at least one --target"));
    }

    void messagesBetweenPanes()
    {
        Store s;
        FakeTerminals t;
        const QString ws = s.addWorkspace("w");
        const QString a = s.addSession(ws, "a", {}), b = s.addSession(ws, "b", {});
        const QString pa = QUuid::createUuid().toString(QUuid::WithoutBraces), pb = QUuid::createUuid().toString(QUuid::WithoutBraces);
        t.panes = {{a, {pa}}, {b, {pb}}};
        const QString me = a + ":" + pa;
        QCOMPARE(call(s, t, "msg.send", {}, {{"body", "hi"}})["error"].toString(), QStringLiteral("msg.send requires --to or --all"));
        QCOMPARE(call(s, t, "msg.send", {}, {{"body", "hi"}, {"identity", a + ":left"}, {"all", true}})["error"].toString(),
                 QStringLiteral("identity \"%1:left\" must name a pane id, not a role").arg(a));
        QJsonObject r = call(s, t, "msg.send", {}, {{"body", "hi"}, {"identity", me}, {"recipients", QJsonArray{b + ":left", a + ":right"}}})["result"].toObject();
        QCOMPARE(r["delivered"].toArray(), QJsonArray{b + ":" + pb});
        QCOMPARE(r["rejected"][0]["reason"].toString(), QStringLiteral("unknown pane"));
        QCOMPARE(t.events.last()["kind"].toString(), QStringLiteral("message"));
        QVERIFY(call(s, t, "msg.send", {}, {{"body", "all"}, {"identity", me}, {"all", true}})["ok"].toBool()); // not to the sender
        QCOMPARE(call(s, t, "msg.read", {}, {{"identity", me}})["result"]["messages"].toArray().size(), 0);
        const QJsonObject inbox = call(s, t, "msg.read", {}, {{"identity", b + ":" + pb}})["result"].toObject();
        QCOMPARE(inbox["messages"].toArray().size(), 2);
        QCOMPARE(inbox["messages"][0]["from"].toString(), me);
        QCOMPARE(inbox["messages"][0]["body"].toString(), QStringLiteral("hi"));
        QCOMPARE(call(s, t, "msg.ack", {}, {{"identity", b + ":" + pb}, {"ids", QJsonArray{inbox["messages"][0]["id"]}}})["result"]["acked"].toArray().size(), 1);
        const QJsonObject rest = call(s, t, "msg.read", {}, {{"identity", b + ":" + pb}, {"ack", true}})["result"].toObject();
        QCOMPARE(rest["acked"].toArray().size(), 1);
        QCOMPARE(call(s, t, "msg.read", {}, {{"identity", b + ":" + pb}})["result"]["messages"].toArray().size(), 0);
        QCOMPARE(call(s, t, "msg.read")["error"].toString(), QStringLiteral("msg.read requires an identity: --as SESSION:PANE-ID"));
    }

    void aDeferredReplyIsTheFirstAnswer()
    {
        const auto reply = deferReply(QStringLiteral("late"));
        const std::function<QJsonObject()> job = takeDeferred();
        QVERIFY(job);
        reply({{"ok", true}});
        reply({{"ok", false}});
        QCOMPARE(job()["ok"].toBool(), true);
    }

    void absentFeaturesAndArgumentRules()
    {
        Store s;
        FakeTerminals t;
        const QString id = call(s, t, "session.new")["result"]["id"].toString();
        QStringList absent{"zmx.list", "quick.type", "session.scratch", "session.background", "surface.cursor", "config.reload",
                           "session.restart"};
#ifndef ELIS_HAS_WEBENGINE
        absent << "session.page" << "session.companion.page";
        absent << "session.overlay.follow" << "session.overlay.search" << "session.overlay.changes" << "session.overlay.files" << "session.overlay.wrap";
#endif
        for (const QString &cmd : std::as_const(absent))
            QVERIFY2(call(s, t, cmd, id)["error"].toString().startsWith(cmd + QStringLiteral(" is not supported on this platform (")), qPrintable(cmd));
        QVERIFY(unsupportedReason(QStringLiteral("session.overlay.copy")).isEmpty());
        QVERIFY(call(s, t, "no.such")["error"].toString().startsWith(QStringLiteral("unknown command")));
        QCOMPARE(pickArgsError({}), QStringLiteral("pick.open requires items"));
        QCOMPARE(pickArgsError({{"items", QJsonArray{QJsonObject{{"id", "a"}, {"label", "A"}}, QJsonObject{{"id", "a"}, {"label", "B"}}}}}),
                 QStringLiteral("pick item ids must be unique"));
        QCOMPARE(pickArgsError({{"items", QJsonArray{QJsonObject{{"id", "a"}, {"label", "A"}}}}, {"selection", "z"}}), QStringLiteral("pick select must name an item id"));
        QJsonObject ask{{"title", "Name?"}, {"input", "line"}};
        QCOMPARE(askArgsError(&ask), QString());
        QCOMPARE(ask["buttons"].toArray().size(), 2); // a form gets OK / Cancel
        QJsonObject bad{{"title", "x"}, {"buttons", QJsonArray{QJsonObject{{"id", "y"}, {"label", "Y"}, {"hotkey", "yy"}}}}};
        QCOMPARE(askArgsError(&bad), QStringLiteral("ask button hotkey must be one ASCII letter"));
        QJsonObject none{{"title", "x"}};
        QCOMPARE(askArgsError(&none), QStringLiteral("ask.open requires buttons"));
        QCOMPARE(call(s, t, "ask.open", id, {{"title", ""}})["error"].toString(), QStringLiteral("ask.open requires a title"));
        QVERIFY(call(s, t, "ask.open", id, ask)["ok"].toBool());
        QCOMPARE(t.appCmd, QStringLiteral("ask.open"));
        QCOMPARE(call(s, t, "pick.result")["error"].toString(), QStringLiteral("pick.result requires a pick id"));
        QCOMPARE(call(s, t, "session.search", id, {{"to", "up"}})["error"].toString(), QStringLiteral("session.search --to must be next|prev|close"));
    }

    void workspaceNewCollapsedFolderAndFolderCommand()
    {
        QTemporaryDir tmp;
        const QString proj = tmp.filePath("proj"), sub = tmp.filePath("proj/sub"), deep = tmp.filePath("proj/sub/leaf");
        QVERIFY(QDir().mkpath(deep));

        Store s;
        FakeTerminals t;
        const QString w1 = call(s, t, "workspace.new", {}, {{"name", "main"}})["result"]["id"].toString();
        const QString s1 = s.addSession(w1, "s1", {});
        s.select(s1);
        s.focusWorkspace(w1, "on");
        QVERIFY(s.focusEnabled);

        // --folder validation on workspace.new refuses before creating anything
        QCOMPARE(call(s, t, "workspace.new", {}, {{"name", "bad"}, {"folder", "   "}})["error"].toString(),
                 QStringLiteral("project folder must not be blank"));
        QCOMPARE(call(s, t, "workspace.new", {}, {{"name", "bad"}, {"folder", "/"}})["error"].toString(),
                 QStringLiteral("project folder must not be / or the home folder"));
        QCOMPARE(call(s, t, "workspace.new", {}, {{"name", "bad"}, {"folder", "~"}})["error"].toString(),
                 QStringLiteral("project folder must not be / or the home folder"));
        QCOMPARE(call(s, t, "workspace.new", {}, {{"name", "bad"}, {"folder", QDir::homePath()}})["error"].toString(),
                 QStringLiteral("project folder must not be / or the home folder"));
        QCOMPARE(call(s, t, "workspace.new", {}, {{"name", "bad"}, {"folder", tmp.filePath("missing")}})["error"].toString(),
                 QStringLiteral("no such directory: %1").arg(QDir::cleanPath(tmp.filePath("missing"))));
        QCOMPARE(s.workspaces.size(), 1);

        // --collapsed creates folded, outside the active focus set, without stealing active workspace
        const QString w2 = call(s, t, "workspace.new", {}, {{"name", "folded"}, {"collapsed", true}, {"folder", proj + "/"}})["result"]["id"].toString();
        QVERIFY(s.collapsed.contains(w2));
        QVERIFY(!s.focused.contains(w2));
        QCOMPARE(s.workspace(w2)->projectFolder, QDir::cleanPath(proj));
        const QJsonArray wsNodes = call(s, t, "tree")["result"]["tree"]["workspaces"].toArray();
        QVERIFY(wsNodes[0]["active"].toBool());
        QVERIFY(!wsNodes[1]["active"].toBool());
        QVERIFY(wsNodes[1]["collapsed"].toBool());
        QCOMPARE(wsNodes[1]["projectFolder"].toString(), QDir::cleanPath(proj));
        QVERIFY(!wsNodes[0].toObject().contains("projectFolder"));

        // workspace.folder set / clear and validation errors
        QCOMPARE(call(s, t, "workspace.folder", w1, {{"mode", "bogus"}})["error"].toString(),
                 QStringLiteral("invalid folder mode: bogus (set|clear)"));
        QCOMPARE(call(s, t, "workspace.folder", w1, {{"mode", "set"}})["error"].toString(),
                 QStringLiteral("workspace.folder set requires a folder"));
        QCOMPARE(call(s, t, "workspace.folder", w1, {{"mode", "clear"}, {"folder", proj}})["error"].toString(),
                 QStringLiteral("workspace.folder clear takes no folder"));
        QCOMPARE(call(s, t, "workspace.folder", "no-such-ws", {{"mode", "set"}, {"folder", "/"}})["error"].toString(),
                 QStringLiteral("project folder must not be / or the home folder"));
        QVERIFY(call(s, t, "workspace.folder", w1, {{"mode", "set"}, {"folder", sub}})["ok"].toBool());
        QCOMPARE(s.workspace(w1)->projectFolder, QDir::cleanPath(sub));

        // deepest projectFolder wins for session.new --cwd, regardless of newSessionDirectory setting
        s.settings.newSessionDirectory = "home";
        const QString inSub = call(s, t, "session.new", {}, {{"cwd", deep}})["result"]["id"].toString();
        QCOMPARE(s.workspaceOf(inSub)->id, w1);
        const QString inProj = call(s, t, "session.new", {}, {{"cwd", proj}})["result"]["id"].toString();
        QCOMPARE(s.workspaceOf(inProj)->id, w2);

        // persistence round-trip preserves projectFolder
        Store restored;
        restored.fromJson(s.toJson());
        QCOMPARE(restored.workspace(w1)->projectFolder, QDir::cleanPath(sub));
        QCOMPARE(restored.workspace(w2)->projectFolder, QDir::cleanPath(proj));

        // clear removes projectFolder
        QVERIFY(call(s, t, "workspace.folder", w1, {{"mode", "clear"}})["ok"].toBool());
        QVERIFY(s.workspace(w1)->projectFolder.isEmpty());
        QVERIFY(!call(s, t, "tree")["result"]["tree"]["workspaces"].toArray()[0].toObject().contains("projectFolder"));
    }

    void workspaceSelectEmptyAndMove()
    {
        Store s;
        FakeTerminals t;
        const QString w1 = call(s, t, "workspace.new", {}, {{"name", "one"}})["result"]["id"].toString();
        const QString a = s.addSession(w1, "a", {});
        s.select(a);
        const QString w2 = call(s, t, "workspace.new", {}, {{"name", "two"}, {"collapsed", true}})["result"]["id"].toString();
        const QString w3 = call(s, t, "workspace.new", {}, {{"name", "three"}, {"collapsed", true}})["result"]["id"].toString();

        // selecting an empty workspace succeeds and makes it active in tree
        s.focusWorkspace(w1, "on");
        QVERIFY(call(s, t, "workspace.select", w2)["ok"].toBool());
        QVERIFY(s.focused.contains(w2)); // revealed in focus set
        QString err;
        QCOMPARE(s.resolveWorkspace({}, &err), w2);
        const QJsonArray ws = call(s, t, "tree")["result"]["tree"]["workspaces"].toArray();
        QVERIFY(!ws[0]["active"].toBool());
        QVERIFY(ws[1]["active"].toBool());

        // re-selecting the selected session changes nothing, so a sidebar rebuild cannot re-enter
        QSignalSpy changes(&s, &Store::changed);
        s.select(a);
        QCOMPARE(changes.count(), 0);
        QCOMPARE(s.resolveWorkspace({}, &err), w2);
        // selecting w1 again restores w1 as active even though s.selected was still 'a'
        QVERIFY(call(s, t, "workspace.select", w1)["ok"].toBool());
        QCOMPARE(s.resolveWorkspace({}, &err), w1);

        // workspace.move --to up|down|top|bottom and validation
        QCOMPARE(call(s, t, "workspace.move", w1, {})["error"].toString(), QStringLiteral("workspace.move requires --to"));
        QCOMPARE(call(s, t, "workspace.move", "no-such", {{"to", "sideways"}})["error"].toString(),
                 QStringLiteral("workspace.move --to must be up|down|top|bottom"));
        auto order = [&] {
            QStringList ids;
            for (const auto &w : s.workspaces)
                ids << w.id;
            return ids;
        };
        QCOMPARE(order(), (QStringList{w1, w2, w3}));
        QVERIFY(call(s, t, "workspace.move", w1, {{"to", "up"}})["ok"].toBool()); // boundary no-op
        QCOMPARE(order(), (QStringList{w1, w2, w3}));
        QVERIFY(call(s, t, "workspace.move", w1, {{"to", "down"}})["ok"].toBool());
        QCOMPARE(order(), (QStringList{w2, w1, w3}));
        QVERIFY(call(s, t, "workspace.move", w3, {{"to", "top"}})["ok"].toBool());
        QCOMPARE(order(), (QStringList{w3, w2, w1}));
        QVERIFY(call(s, t, "workspace.move", w3, {{"to", "bottom"}})["ok"].toBool());
        QCOMPARE(order(), (QStringList{w2, w1, w3}));
    }

    void sessionMoveDirectionsAnchorsAndCompanions()
    {
        Store s;
        FakeTerminals t;
        const QString w1 = s.addWorkspace("w1"), w2 = s.addWorkspace("w2");
        const QString a = s.addSession(w1, "a", {}), b = s.addSession(w1, "b", {}), c = s.addSession(w1, "c", {});
        const QString bComp1 = s.addCompanion(b, "bc1", {}), bComp2 = s.addCompanion(b, "bc2", {});
        const QString d = s.addSession(w2, "d", {});

        // argument conflict validation
        QCOMPARE(call(s, t, "session.move", a, {{"after", b}, {"before", c}})["error"].toString(),
                 QStringLiteral("use either --after or --before, not both"));
        QCOMPARE(call(s, t, "session.move", a, {{"after", b}, {"to", "up"}})["error"].toString(),
                 QStringLiteral("session.move takes --after/--before or --to, not both"));
        QCOMPARE(call(s, t, "session.move", a, {{"before", b}, {"workspace", "w2"}})["error"].toString(),
                 QStringLiteral("session.move takes --after/--before or a workspace, not both"));
        QCOMPARE(call(s, t, "session.move", a, {{"to", "up"}, {"workspace", "w2"}})["error"].toString(),
                 QStringLiteral("session.move takes either --to or a workspace, not both"));
        QCOMPARE(call(s, t, "session.move", a, {{"to", "left"}})["error"].toString(),
                 QStringLiteral("session.move --to must be up|down|top|bottom"));
        QCOMPARE(call(s, t, "session.move", a, {{"to", "up"}, {"targets", QJsonArray{a, c}}})["error"].toString(),
                 QStringLiteral("session.move --target can be repeated only with a workspace or --after/--before"));
        QCOMPARE(call(s, t, "session.move", a, {})["error"].toString(),
                 QStringLiteral("session.move requires --to or a workspace"));

        auto idsIn = [&](const QString &ws) {
            QStringList ids;
            for (const auto &x : s.workspace(ws)->sessions)
                ids << x.id;
            return ids;
        };
        // --to on top-level session moves its companion group as a unit
        QCOMPARE(idsIn(w1), (QStringList{a, b, bComp1, bComp2, c}));
        QVERIFY(call(s, t, "session.move", b, {{"to", "up"}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{b, bComp1, bComp2, a, c}));
        QVERIFY(call(s, t, "session.move", b, {{"to", "bottom"}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{a, c, b, bComp1, bComp2}));
        QVERIFY(call(s, t, "session.move", b, {{"to", "top"}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{b, bComp1, bComp2, a, c}));

        // --to on a companion reorders among its siblings
        QVERIFY(call(s, t, "session.move", bComp2, {{"to", "up"}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{b, bComp2, bComp1, a, c}));
        QVERIFY(call(s, t, "session.move", bComp2, {{"to", "down"}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{b, bComp1, bComp2, a, c}));

        // --after on a parent with companions places after its companion group
        QVERIFY(call(s, t, "session.move", c, {{"after", b}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{b, bComp1, bComp2, c, a}));

        // companion move restrictions
        static const QString compErr = QStringLiteral("a companion moves only among its siblings; use --parent to move it under another session");
        QCOMPARE(call(s, t, "session.move", bComp1, {{"workspace", w2}})["error"].toString(), compErr);
        QCOMPARE(call(s, t, "session.move", bComp1, {{"before", b}})["error"].toString(), compErr);
        QCOMPARE(call(s, t, "session.move", bComp1, {{"after", d}})["error"].toString(), compErr);
        QVERIFY(call(s, t, "session.move", bComp1, {{"after", bComp2}})["ok"].toBool());
        QCOMPARE(idsIn(w1), (QStringList{b, bComp2, bComp1, c, a}));

        // batch move with --before across workspaces
        QCOMPARE(call(s, t, "session.move", {}, {{"targets", QJsonArray{c, a}}, {"before", d}})["result"]["affected"].toInt(), 2);
        QCOMPARE(idsIn(w2), (QStringList{c, a, d}));
        QCOMPARE(call(s, t, "session.move", {}, {{"targets", QJsonArray{c, a}}, {"before", d}})["result"]["affected"].toInt(), 0); // in place
        QCOMPARE(call(s, t, "session.move", {}, {{"targets", QJsonArray{}}, {"workspace", w1}})["error"].toString(),
                 QStringLiteral("session.move requires at least one --target"));
        QCOMPARE(call(s, t, "session.move", {}, {{"targets", QJsonArray{c, a}}, {"workspace", w1}})["result"]["affected"].toInt(), 2);
        QCOMPARE(idsIn(w1), (QStringList{b, bComp2, bComp1, c, a}));
        QCOMPARE(call(s, t, "session.move", {}, {{"targets", QJsonArray{c, a}}, {"workspace", w1}})["result"]["affected"].toInt(), 0); // already there
    }

    static QString slurp(const QString &path)
    {
        QFile f(path);
        return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()) : QString();
    }

    static void spit(const QString &path, const QString &text)
    {
        QDir().mkpath(QFileInfo(path).absolutePath());
        QFile f(path);
        QVERIFY(f.open(QIODevice::WriteOnly | QIODevice::Truncate));
        f.write(text.toUtf8());
    }

    void agentHooksInstallerMergesAndIsIdempotent()
    {
        QTemporaryDir tmp;
        const QString home = tmp.path(), bundle = QStringLiteral(ELIS_SOURCE_AGENT_STATUS), pkg = Install::packageDir(home);
        const QString settings = home + "/.claude/settings.json";
        spit(home + "/real-settings.json",
             R"({"model":"opus","hooks":{"Stop":[{"hooks":[{"type":"command","command":"/old/share/elis/agent-status/elis-claude-status.sh completed --auto-reset"}]}],)"
             R"("PreCompact":[{"hooks":[{"type":"command","command":"mine"}]}]}})");
        QDir().mkpath(home + "/.claude");
        QVERIFY(QFile::link(home + "/real-settings.json", settings)); // a dotfiles-managed link
        spit(home + "/.codex/config.toml", "model = \"o3\"\nnotify = [\"/x/codex-notify.sh\"]\n\n[profiles.a]\nmodel = \"x\"\n");
        QDir().mkpath(home + "/.pi/agent");
        QDir().mkpath(home + "/.gemini/antigravity-cli");
        QDir().mkpath(home + "/.config/opencode");
        spit(home + "/.bashrc", "export A=1");

        Install::Report r = Install::agentHooks(home, bundle, QCoreApplication::applicationFilePath(), {1, {}});
        QVERIFY2(r.error.isEmpty(), qPrintable(r.error));
        QCOMPARE(r.title, QStringLiteral("Agent Status Hooks Installed"));
        QVERIFY(QFileInfo(settings).isSymLink());
        const QJsonObject root = QJsonDocument::fromJson(slurp(settings).toUtf8()).object();
        const QString adapter = Install::shellQuote(pkg + "/elis-claude-status.sh");
        QCOMPARE(root["model"].toString(), QStringLiteral("opus"));
        QCOMPARE(root["hooks"]["Stop"].toArray().size(), 1); // the older install's hook migrated, not duplicated
        QCOMPARE(root["hooks"]["Stop"][0]["hooks"][0]["command"].toString(), adapter + " completed --auto-reset");
        QCOMPARE(root["hooks"]["Notification"][0]["matcher"].toString(), QStringLiteral("permission_prompt"));
        QCOMPARE(root["hooks"]["UserPromptSubmit"][0]["hooks"][0]["command"].toString(), adapter + " active --blink");
        QCOMPARE(root["hooks"]["PostToolUse"].toArray().size(), 2);
        QCOMPARE(root["hooks"]["PostToolUse"][1]["matcher"].toString(), QStringLiteral("TodoWrite|TaskCreate|TaskUpdate"));
        QCOMPARE(root["hooks"]["PostToolUse"][1]["hooks"][0]["command"].toString(), adapter + " progress");
        QCOMPARE(root["hooks"]["PreCompact"][0]["hooks"][0]["command"].toString(), QStringLiteral("mine"));
        QVERIFY(root["env"]["CLAUDE_CODE_PLUGIN_DIRS"].toString().endsWith("/claude-mods/swarm-companion"));
        QVERIFY(slurp(settings + ".bak").contains("/old/share"));
        QVERIFY(slurp(pkg + "/elis-agent-status.sh").contains("ELISCTL=" + Install::shellQuote(QCoreApplication::applicationFilePath())));
        QVERIFY(slurp(home + "/.bashrc").startsWith("export A=1\n\n# >>> elis agent-status >>>\nsource "));
        QVERIFY(slurp(home + "/.zshrc").contains("integration.sh"));
        const QString toml = slurp(home + "/.codex/config.toml");
        QVERIFY(!toml.contains("codex-notify.sh"));
        QVERIFY(toml.contains("[[hooks.Stop.hooks]]") && toml.contains("elis-codex-status.sh' stop\""));
        QVERIFY(toml.contains("[profiles.a]"));
        QVERIFY(QFileInfo::exists(home + "/.pi/agent/extensions/elis-status.ts"));
        QVERIFY(slurp(home + "/.gemini/config/plugins/elis-status/hooks.json").contains("elis-antigravity-status.sh"));
        QVERIFY(QFileInfo::exists(home + "/.config/opencode/plugins/elis-status.js"));

        const QString before = slurp(settings), rc = slurp(home + "/.bashrc");
        spit(home + "/.codex/config.toml", toml + ""); // unchanged
        r = Install::agentHooks(home, bundle, QCoreApplication::applicationFilePath(), {1, {}});
        QCOMPARE(slurp(settings), before);
        QCOMPARE(slurp(home + "/.bashrc"), rc);
        QCOMPARE(slurp(home + "/.codex/config.toml"), toml);
        QVERIFY(r.text().contains("Codex lifecycle hooks are already present"));
        QVERIFY(r.text().contains("Pi lifecycle extension is already current"));
        QVERIFY(r.text().contains("Antigravity CLI status plugin is already current"));

        // v2 replaces the v1 plugin we own
        QDir().mkpath(home + "/oc2");
        r = Install::agentHooks(home, bundle, QCoreApplication::applicationFilePath(), {2, home + "/oc2"});
        QVERIFY(QFileInfo::exists(home + "/oc2/plugins/elis-v2/tui.js"));
        QVERIFY(r.text().contains("OpenCode v2 status plugin installed"));
    }

    void agentHooksInstallerLeavesWhatItCannotMerge()
    {
        QTemporaryDir tmp;
        const QString home = tmp.path();
        spit(home + "/.claude/settings.json", "[1, 2]");
        spit(home + "/.codex/config.toml", "[hooks]\nfoo = 1\n");
        spit(home + "/.pi/agent/extensions/elis-status.ts", "// my own\n");
        QDir().mkpath(home + "/.gemini/antigravity-cli");
        spit(home + "/.gemini/config/plugins/elis-status/plugin.json", "{\"name\": \"mine\"}");
        const Install::Report r = Install::agentHooks(home, QStringLiteral(ELIS_SOURCE_AGENT_STATUS), {}, {0, {}});
        QVERIFY(r.warning);
        QCOMPARE(slurp(home + "/.claude/settings.json"), QStringLiteral("[1, 2]"));
        QCOMPARE(slurp(home + "/.codex/config.toml"), QStringLiteral("[hooks]\nfoo = 1\n"));
        QCOMPARE(slurp(home + "/.pi/agent/extensions/elis-status.ts"), QStringLiteral("// my own\n"));
        QVERIFY(!QFileInfo::exists(home + "/.gemini/config/plugins/elis-status/hooks.json"));
        QVERIFY(r.text().contains("NOT added") && r.text().contains("already defines its own hooks") && r.text().contains("user-owned"));
        QVERIFY(r.text().contains("OpenCode status plugin installation was skipped."));
        QCOMPARE(Install::agentHooks(home, home + "/nowhere", {}, {}).error, QStringLiteral("The agent-status scripts are not bundled in this build."));
    }

    void commandLineToolAndSkillInstallers()
    {
        QTemporaryDir tmp;
        const QString home = tmp.path(), ctl = QCoreApplication::applicationFilePath();
        Install::Report r = Install::commandLineTool(home, ctl);
        QCOMPARE(QFileInfo(home + "/.local/bin/elisctl").symLinkTarget(), ctl);
        r = Install::commandLineTool(home, ctl);
        QVERIFY(r.lines.first().contains("already"));
        QFile::remove(home + "/.local/bin/elisctl");
        spit(home + "/.local/bin/elisctl", "#!/bin/sh\n");
        r = Install::commandLineTool(home, ctl);
        QVERIFY(r.warning && r.lines.first().contains("left untouched"));
        QCOMPARE(Install::commandLineTool(home, home + "/missing").error, QStringLiteral("elisctl is not bundled in this build."));

        const QString bundle = home + "/bundle";
        spit(bundle + "/SKILL.md", "---\nname: elis\n---\n<!-- elis-skill -->\n");
        spit(bundle + "/reference.md", "ref\n");
        QDir().mkpath(home + "/.codex");
        spit(home + "/.claude/skills/elis/SKILL.md", "someone else's\n");
        r = Install::skill(home, bundle);
        QVERIFY(r.warning);
        QCOMPARE(slurp(home + "/.claude/skills/elis/SKILL.md"), QStringLiteral("someone else's\n"));
        QCOMPARE(slurp(home + "/.codex/skills/elis/reference.md"), QStringLiteral("ref\n"));
        QVERIFY(r.text().contains("Codex: " + home + "/.codex/skills/elis") && r.text().contains("left untouched"));
        spit(home + "/.claude/skills/elis/SKILL.md", "<!-- elis-skill --> old\n"); // ours: replaced
        r = Install::skill(home, bundle);
        QVERIFY(!r.warning);
        QVERIFY(QFileInfo::exists(home + "/.claude/skills/elis/reference.md"));
        QCOMPARE(Install::skill(home, home + "/none").error, QStringLiteral("The agent skill is not bundled in this build."));
    }
};

QTEST_GUILESS_MAIN(TestCore)
#include "test_core.moc"
