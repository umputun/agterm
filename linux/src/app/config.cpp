// MainWindow's config side: keymap.conf, hooks.conf, the theme picker, appearance and terminal notifications.
#include "mainwindow.h"

#include "filepanel.h"
#include "hooks.h"
#include "palette.h"
#ifdef ELIS_HAS_WEBENGINE
#include "pageoverlay.h"
#endif
#include "paths.h"
#include "sidebar.h"
#include "store.h"
#include "zmx.h"
#include "elis_bridge.h"

#include <KConfig>
#include <KConfigGroup>
#include <KNotification>
#include <KParts/ReadOnlyPart>
#include <KSharedConfig>
#include <KWindowEffects>
#include <kde_terminal_interface.h>

#include <QAbstractScrollArea>
#include <QAction>
#include <QApplication>
#include <QClipboard>
#include <QDBusConnection>
#include <QDir>
#include <QDirIterator>
#include <QFile>
#include <QFileInfo>
#include <QJsonArray>
#include <QMenuBar>
#include <QPointer>
#include <QProcess>
#include <QRegularExpression>
#include <QSplitter>
#include <QStandardPaths>
#include <QStatusBar>
#include <QTimer>
#include <QToolBar>
#include <QWheelEvent>

#include "konsoleprivate.h"

static QString readText(const QString &path, QString *error)
{
    QFile f(path);
    if (f.open(QIODevice::ReadOnly))
        return QString::fromUtf8(f.readAll());
    if (f.exists())
        *error = f.errorString();
    return {};
}

static void writeIfMissing(const QString &path, const QString &text)
{
    if (QFile f(path); !f.exists() && f.open(QIODevice::WriteOnly))
        f.write(text.toUtf8());
}

QString MainWindow::configDir() const
{
    return configDirectory(m_store.settings.configDirectory, qEnvironmentVariable("ELIS_STATE_DIR"), QDir::homePath());
}

void MainWindow::loadConfig()
{
    QDir().mkpath(configDir());
    writeIfMissing(configDir() + QStringLiteral("/keymap.conf"), starterKeymap(m_defaultKeys));
    writeIfMissing(configDir() + QStringLiteral("/hooks.conf"), starterHooks());
    setProperty("elisConfigDir", configDir());
    reloadKeymap();
    reloadHooks();
}

int MainWindow::reloadKeymap()
{
    QString error;
    const QString path = configDir() + QStringLiteral("/keymap.conf");
    m_keymap = parseKeymap(readText(path, &error), m_defaultKeys);
    if (!error.isEmpty())
        m_keymap.diagnostics.prepend({0, QStringLiteral("could not read keymap.conf: %1").arg(error)});
    auto sequences = [](const QStringList &keys) {
        QList<QKeySequence> out;
        for (const QString &k : keys)
            out << QKeySequence(k, QKeySequence::PortableText);
        return out;
    };
    for (auto it = m_keymap.bindings.begin(); it != m_keymap.bindings.end(); ++it)
        if (QAction *a = m_actions.value(it.key()))
            a->setShortcuts(sequences(it.value()));
    qDeleteAll(m_customActions);
    m_customActions.clear();
    for (const CustomCommand &c : std::as_const(m_keymap.commands)) {
        auto *a = new QAction(c.name, this);
        a->setShortcuts(sequences(c.keys));
        a->setShortcutContext(Qt::WindowShortcut);
        a->setProperty("elisCustom", true);
        connect(a, &QAction::triggered, this, [this, name = c.name] { runCustomCommand(name, m_store.selected); });
        addAction(a);
        m_customActions << a;
    }
    stripPartShortcuts();
    if (!m_keymap.diagnostics.isEmpty())
        statusBar()->showMessage(tr("keymap.conf: %n issue(s), see Settings > Key Mapping", nullptr, int(m_keymap.diagnostics.size())), 5000);
    return int(m_keymap.diagnostics.size());
}

int MainWindow::reloadHooks()
{
    return m_hooks->load(configDir() + QStringLiteral("/hooks.conf"));
}

void MainWindow::editConfigFile(const QString &path)
{
    // $VISUAL/$EDITOR in a 95% overlay; the file reloads when the editor quits
    QDir().mkpath(QFileInfo(path).path());
    writeIfMissing(path, path.endsWith(QLatin1String("keymap.conf")) ? starterKeymap(m_defaultKeys) : starterHooks());
    QString quoted = path;
    quoted.replace(QLatin1Char('\''), QStringLiteral("'\\''"));
    // resolved here: the pane's shell may be fish, which has no ${VAR:-default}
    const QString editor = qEnvironmentVariable("VISUAL", qEnvironmentVariable("EDITOR", QStringLiteral("vi")));
    const QString command = QStringLiteral("%1 '%2'").arg(editor, quoted);
    if (!m_store.session(m_store.selected))
        newSession(currentWorkspace());
    QString error;
    const bool keymap = path.endsWith(QLatin1String("keymap.conf"));
    if (!openOverlay(m_store.selected, {}, command, QFileInfo(path).path(), 95, 0, 0, {}, false, [this, keymap] { keymap ? reloadKeymap() : reloadHooks(); }, &error))
        QApplication::beep(), statusBar()->showMessage(error, 3000);
}

QList<KParts::ReadOnlyPart *> MainWindow::parts() const
{
    QList<KParts::ReadOnlyPart *> out;
    for (const Panes &p : m_panes)
        for (KParts::ReadOnlyPart *part : {p.main, p.right})
            if (part)
                out << part;
    return out;
}

QObject *MainWindow::sessionOf(KParts::ReadOnlyPart *part) const
{
    auto *t = qobject_cast<TerminalInterface *>(part);
    const int pid = t ? t->terminalProcessId() : -1;
    for (int n = 1; pid > 0 && n < 4096; ++n) {
        QObject *o = QDBusConnection::sessionBus().objectRegisteredAt(QStringLiteral("/Sessions/%1").arg(n));
        int sessionPid = -1;
        if (o && QMetaObject::invokeMethod(o, "processId", Q_RETURN_ARG(int, sessionPid)) && sessionPid == pid)
            return o;
    }
    return nullptr;
}

QStringList MainWindow::themes() const
{
    // Konsole bundles its schemes as resources of the part's library; the user's live in the data dirs
    QStringList dirs{QStringLiteral(":/konsole/color-schemes")};
    dirs << QStandardPaths::locateAll(QStandardPaths::GenericDataLocation, QStringLiteral("konsole"), QStandardPaths::LocateDirectory);
    QStringList names;
    for (const QString &d : std::as_const(dirs))
        for (QDirIterator it(d, {QStringLiteral("*.colorscheme")}, QDir::Files); it.hasNext();)
            names << it.nextFileInfo().completeBaseName();
    names.removeDuplicates();
    names.sort(Qt::CaseInsensitive);
    return names;
}

// what the default profile itself sets, so a cleared setting goes back to it
struct ProfileLook {
    QString scheme, cursorShape, blink;
};
static ProfileLook profileLook()
{
    ProfileLook look{QStringLiteral("Breeze"), QStringLiteral("0"), QStringLiteral("false")}; // Konsole's FALLBACK profile
    const QString name = KSharedConfig::openConfig()->group(QStringLiteral("Desktop Entry")).readEntry("DefaultProfile", QString());
    const QString file = name.isEmpty() ? QString() : QStandardPaths::locate(QStandardPaths::GenericDataLocation, QStringLiteral("konsole/") + name);
    if (!file.isEmpty()) {
        KConfig profile(file, KConfig::SimpleConfig);
        look.scheme = profile.group(QStringLiteral("Appearance")).readEntry("ColorScheme", look.scheme);
        look.cursorShape = profile.group(QStringLiteral("Cursor Options")).readEntry("CursorShape", look.cursorShape);
        look.blink = profile.group(QStringLiteral("Terminal Features")).readEntry("BlinkingCursorEnabled", look.blink);
    }
    return look;
}

QJsonObject MainWindow::terminalTheme() const
{
    // the active Konsole scheme's colours, read from its file: the part does not expose them
    const QString name = !m_previewTheme.isEmpty() ? m_previewTheme : m_store.settings.theme.isEmpty() ? profileLook().scheme : m_store.settings.theme;
    QString path = QStandardPaths::locate(QStandardPaths::GenericDataLocation, QStringLiteral("konsole/%1.colorscheme").arg(name));
    QFile f(path.isEmpty() ? QStringLiteral(":/konsole/color-schemes/%1.colorscheme").arg(name) : path);
    QHash<QString, QString> colors; // group -> #rrggbb
    if (f.open(QIODevice::ReadOnly | QIODevice::Text)) {
        QString group;
        for (const QString &line : QString::fromUtf8(f.readAll()).split(QLatin1Char('\n'))) {
            const QString t = line.trimmed();
            if (t.startsWith(QLatin1Char('[')) && t.endsWith(QLatin1Char(']')))
                group = t.mid(1, t.size() - 2);
            else if (t.startsWith(QLatin1String("Color="))) {
                const QStringList rgb = t.mid(6).split(QLatin1Char(','));
                if (rgb.size() == 3)
                    colors.insert(group, QColor(rgb[0].toInt(), rgb[1].toInt(), rgb[2].toInt()).name());
            }
        }
    }
    QJsonArray palette;
    for (const QString &suffix : {QString(), QStringLiteral("Intense")})
        for (int i = 0; i < 8; ++i)
            palette << colors.value(QStringLiteral("Color%1%2").arg(i).arg(suffix));
    const QColor bg(colors.value(QStringLiteral("Background"), QStringLiteral("#232627")));
    return {{"background", bg.name()},
            {"foreground", colors.value(QStringLiteral("Foreground"), QStringLiteral("#fcfcfc"))},
            {"dark", bg.lightness() < 128},
            {"palette", palette}};
}

void MainWindow::applyAppearance(KParts::ReadOnlyPart *part)
{
    const Settings &s = m_store.settings;
    const ProfileLook look = profileLook();
    static const QHash<QString, QString> shapes{{QStringLiteral("block"), QStringLiteral("0")}, {QStringLiteral("bar"), QStringLiteral("1")},
                                                {QStringLiteral("underline"), QStringLiteral("2")}};
    // the Session's own profile-change signal (what OSC 50 raises): a per-session override, no profile file written.
    // Part::changeSessionSettings would type the escape sequence into the shell instead.
    const QString command = QStringLiteral("ColorScheme=%1;CursorShape=%2;BlinkingCursorEnabled=%3")
                                .arg(!m_previewTheme.isEmpty() ? m_previewTheme : s.theme.isEmpty() ? look.scheme : s.theme,
                                     shapes.value(s.cursorStyle, look.cursorShape),
                                     s.cursorBlink.isEmpty() ? look.blink : s.cursorBlink == QLatin1String("blink") ? QStringLiteral("true") : QStringLiteral("false"));
    // nothing to override until a setting or a preview asks; after that a revert goes back to the profile's values
    const bool overrides = !m_previewTheme.isEmpty() || !s.theme.isEmpty() || !s.cursorStyle.isEmpty() || !s.cursorBlink.isEmpty();
    if (overrides || part->property("elisLookOverridden").toBool())
        if (QObject *ks = sessionOf(part)) {
            QMetaObject::invokeMethod(ks, "profileChangeCommandReceived", Q_ARG(QString, command));
            part->setProperty("elisLookOverridden", overrides);
        }
    // after the scheme: Konsole resets the view's opacity to the scheme's own whenever it applies one
    KonsolePrivate::setTerminalOpacity(terminalDisplay(part), 1 - qBound(0.0, s.windowTransparency, 90.0) / 100);

    // a Font= profile command does not reach the display; setFont does, and a Ctrl+wheel there and back relays the grid out
    QWidget *display = nullptr;
    for (QWidget *w : part->widget()->findChildren<QWidget *>())
        if (w->inherits("Konsole::TerminalDisplay"))
            display = w;
    if (!display)
        return;
    QFont font = display->property("elisProfileFont").value<QFont>();
    if (!s.fontFamily.isEmpty())
        font.setFamily(s.fontFamily);
    if (s.fontSize > 0)
        font.setPointSizeF(s.fontSize);
    const double base = font.pointSizeF();
    if (display->property("elisBaseFont").toDouble() == base && display->font().family() == font.family())
        return;
    const bool zoomed = qAbs(display->font().pointSizeF() - display->property("elisBaseFont").toDouble()) >= 0.5;
    const double zoom = display->font().pointSizeF();
    if (zoomed)
        font.setPointSizeF(zoom); // an explicit zoom keeps its size, in the new family
    display->setFont(font);
    zoomFontTo(display, font.pointSizeF() + 1);
    zoomFontTo(display, font.pointSizeF());
    display->setProperty("elisBaseFont", base);
}

void MainWindow::previewTheme(const QString &name)
{
    m_previewTheme = name;
    for (KParts::ReadOnlyPart *part : parts())
        applyAppearance(part);
    refreshPageThemes();
}

void MainWindow::selectTheme()
{
    // View > Select Theme…: moving through the list previews on every open terminal; Enter commits, Esc reverts
    const QString committed = m_store.settings.theme;
    QList<Palette::Item> items;
    const QString fallback = profileLook().scheme;
    items.append({tr("Profile default"), tr("the scheme your Konsole profile sets (%1)").arg(fallback),
                  [this] {
                      previewTheme({});
                      Settings s = m_store.settings;
                      s.theme.clear();
                      m_store.setSettings(s);
                  },
                  true, [this, fallback] { previewTheme(fallback); }});
    int current = 0;
    for (const QString &t : themes()) {
        if (t == committed)
            current = int(items.size());
        items.append({t, t == committed ? tr("current") : QString(),
                      [this, t] {
                          previewTheme({});
                          Settings s = m_store.settings;
                          s.theme = t;
                          m_store.setSettings(s);
                      },
                      true, [this, t] { previewTheme(t); }});
    }
    m_palette->open(tr("Select a theme…"), items, false, [this] { previewTheme({}); }, current);
}

void MainWindow::customCommandPalette()
{
    QList<Palette::Item> items;
    for (const CustomCommand &c : std::as_const(m_keymap.commands))
        items.append({c.name, c.raw.isEmpty() ? c.command : c.raw + QStringLiteral("  ") + c.command,
                      [this, name = c.name] { runCustomCommand(name, m_store.selected); }});
    if (items.isEmpty())
        items.append({tr("No custom commands"), tr("define them in keymap.conf (File > Edit Keymap…)"), {}, false});
    m_palette->open(tr("Run a custom command…"), items);
}

void MainWindow::runCustomCommand(const QString &name, const QString &sessionId)
{
    const CustomCommand *c = nullptr;
    for (const CustomCommand &cc : std::as_const(m_keymap.commands))
        if (cc.name == name)
            c = &cc;
    if (!c)
        return;
    const Session *s = m_store.session(sessionId);
    QHash<QString, QString> ctx{{QStringLiteral("AGT_SOCKET"), socketPath()},
                                // shortcut: the PRIMARY selection stands for the pane's selection (Konsole mirrors it there)
                                {QStringLiteral("AGT_SELECTION"), QApplication::clipboard()->text(QClipboard::Selection)}};
    if (s) {
        const Panes p = m_panes.value(s->id);
        const bool right = p.right && p.right->widget()->isAncestorOf(QApplication::focusWidget());
        const QString live = liveCwd(s->id);
        ctx.insert(QStringLiteral("AGT_SESSION_ID"), s->id);
        ctx.insert(QStringLiteral("AGT_SESSION_NAME"), s->displayName());
        ctx.insert(QStringLiteral("AGT_SESSION_PWD"), live.isEmpty() ? s->cwd : live);
        ctx.insert(QStringLiteral("AGT_WORKSPACE_ID"), m_store.workspaceOf(s->id)->id);
        ctx.insert(QStringLiteral("AGT_WORKSPACE_NAME"), m_store.workspaceOf(s->id)->name);
        ctx.insert(QStringLiteral("AGT_PANE"), right ? QStringLiteral("right") : QStringLiteral("left"));
    }
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    for (const QString &t : commandTokens())
        env.insert(t, ctx.value(t));
    env.insert(QStringLiteral("PATH"), QCoreApplication::applicationDirPath() + QLatin1Char(':') + env.value(QStringLiteral("PATH")));
    // parentless, so quitting the app neither kills a launched program nor waits for it
    auto *proc = new QProcess;
    proc->setProcessEnvironment(env);
    proc->setStandardInputFile(QProcess::nullDevice());
    proc->setStandardOutputFile(QProcess::nullDevice());
    if (!c->errorHud)
        proc->setStandardErrorFile(QProcess::nullDevice());
    if (QFileInfo(ctx.value(QStringLiteral("AGT_SESSION_PWD"))).isDir())
        proc->setWorkingDirectory(ctx.value(QStringLiteral("AGT_SESSION_PWD")));
    const bool hud = c->errorHud;
    // --error-hud: a failure panel on the session (10 s), with the last stderr line as its detail
    auto failurePanel = [this, sessionId, name, position = c->errorPosition, pane = c->errorPane](const QString &what, const QString &detail) {
        QString clean = detail;
        clean.remove(QRegularExpression(QStringLiteral("\x1b\\[[0-9;?]*[A-Za-z]|[\\x00-\\x1f\\x7f]")));
        QJsonObject spec{{"message", QStringLiteral("%1: %2").arg(name, what).left(256)}, {"position", position}, {"hideAfter", 10}};
        if (!clean.isEmpty())
            spec.insert("detail", clean.left(256));
        const Session *s = m_store.session(sessionId);
        if (pane == QLatin1String("right") && s && s->splitVisible)
            spec.insert("pane", pane); // a missing or hidden pane falls back to the whole session
        QString error;
        if (s && !openHud(sessionId, spec, &error))
            qWarning("error hud for %s refused: %s", qPrintable(name), qPrintable(error)); // a program overlay keeps its slot
    };
    connect(proc, &QProcess::finished, this, [this, proc, name, hud, failurePanel](int code, QProcess::ExitStatus status) {
        if (code != 0 || status == QProcess::CrashExit) {
            const QString what = status == QProcess::CrashExit ? tr("killed by a signal") : tr("exit %1").arg(code);
            QString last;
            if (hud) {
                const QStringList lines = QString::fromUtf8(proc->readAllStandardError().right(16384)).split(QLatin1Char('\n'), Qt::SkipEmptyParts);
                last = lines.isEmpty() ? QString() : lines.last().trimmed();
                failurePanel(what, last);
            }
            notifyFailure(tr("%1 failed").arg(name), what + (last.isEmpty() ? QString() : QStringLiteral("\n") + last));
        }
        proc->deleteLater();
    });
    connect(proc, &QProcess::errorOccurred, this, [this, proc, name, hud, failurePanel](QProcess::ProcessError e) {
        if (e == QProcess::FailedToStart) {
            if (hud)
                failurePanel(proc->errorString(), {});
            notifyFailure(tr("%1 failed").arg(name), proc->errorString());
            proc->deleteLater();
        }
    });
    proc->start(QStringLiteral("/bin/sh"), {QStringLiteral("-c"), expandTokens(c->command, ctx)});
}

void MainWindow::notifyFailure(const QString &title, const QString &body)
{
    if (!m_store.settings.notificationsEnabled) {
        statusBar()->showMessage(title + QStringLiteral(": ") + body, 5000);
        return;
    }
    KNotification::event(KNotification::Error, title, body, QStringLiteral("elis"));
}

void MainWindow::playSound(const QString &name) const
{
    if (name.isEmpty())
        return;
    for (const char *theme : {"ocean", "freedesktop"})
        for (const char *ext : {".oga", ".ogg", ".wav"})
            if (const QString file = QStandardPaths::locate(QStandardPaths::GenericDataLocation,
                                                            QStringLiteral("sounds/%1/stereo/%2%3").arg(QLatin1String(theme), name, QLatin1String(ext)));
                !file.isEmpty()) {
                // pw-play never exits on the 48 kHz Ocean theme files; paplay (pipewire-pulse) plays them
                QProcess::startDetached(QStringLiteral("paplay"), {file}) || QProcess::startDetached(QStringLiteral("pw-play"), {file});
                return;
            }
}

// Konsole hands titles over once per 20 ms, only the last of each OSC number: a re-attach's role report, followed in
// its burst by the replayed screen's title, never arrives as one. So reports are read from the pty's bytes, through
// Konsole::Pty, which is parentless and found from a socket event on its KPtyDevice.
class PtyTap : public QObject
{
public:
    PtyTap(KParts::ReadOnlyPart *part, PartBridge *bridge)
        : QObject(bridge)
        , m_part(part)
        , m_bridge(bridge)
    {
        qApp->installEventFilter(this);
    }

    bool eventFilter(QObject *watched, QEvent *event) override
    {
        if (event->type() != QEvent::SockAct || !watched->parent())
            return false;
        auto *pty = qobject_cast<QProcess *>(watched->parent()->parent());
        auto *t = qobject_cast<TerminalInterface *>(m_part.data());
        if (pty && t && pty->inherits("Konsole::Pty") && pty->processId() > 0 && pty->processId() == t->terminalProcessId()) {
            // connected before the device reads, so this event's bytes come too
            connect(pty, SIGNAL(receivedData(const char *, int)), m_bridge, SLOT(ptyData(const char *, int)));
            qApp->removeEventFilter(this);
            deleteLater();
        }
        return false;
    }

private:
    QPointer<KParts::ReadOnlyPart> m_part;
    PartBridge *m_bridge;
};

void PartBridge::ptyData(const char *data, int length)
{
    // after the emission: a report can retire this part, which closes the Pty
    for (const QString &report : Zmx::roleReports(&m_reportCarry, QByteArray(data, length)))
        QTimer::singleShot(0, this, [this, report] { m_window->paneTitle(m_id, parent(), report); });
}

void MainWindow::watchTerminalNotifications(KParts::ReadOnlyPart *part, PartBridge *bridge)
{
    if (!part->property("elisZmx").toString().isEmpty())
        new PtyTap(part, bridge);
    QObject *session = sessionOf(part);
    QObject *emulation = KonsolePrivate::emulation(session);
    if (!emulation)
        return; // a Konsole without that symbol: no OSC notifications, everything else unaffected
    bridge->session = session;
    connect(emulation, SIGNAL(sessionAttributeChanged(int, QString)), bridge, SLOT(sessionAttribute(int, QString)));
    // OSC 777 notify comes to us, not to Konsole's own banner; the container forms are forwarded by the bridge.
    // Konsole connects handleOsc777 by member pointer, which only a receiver-wide disconnect reaches.
    disconnect(emulation, SIGNAL(osc777Received(QStringList)), session, nullptr);
    connect(emulation, SIGNAL(osc777Received(QStringList)), bridge, SLOT(osc777(QStringList)));
}

void PartBridge::sessionAttribute(int what, const QString &text)
{
    if (what == 0 || what == 2) {
        m_window->paneTitle(m_id, parent(), text);
        m_window->agentTitle(m_id, parent(), text);
    }
    if (what != 9 || text.isEmpty())
        return;
    if (!text.startsWith(QLatin1String("4;"))) // 9;4 is ConEmu's progress report, not a message
        return m_store.notify(m_id, {}, text);
    if (const QJsonObject update = Store::bridgeText(elis_progress_terminal, text); !update.isEmpty())
        m_store.setTerminalProgress(m_id, parent()->property("elisPaneId").toString(), update);
}

void PartBridge::osc777(const QStringList &params)
{
    if (params.value(0) == QLatin1String("notify"))
        m_store.notify(m_id, params.value(1), params.mid(2).join(QLatin1Char(';')));
    else if (session)
        QMetaObject::invokeMethod(session, "handleOsc777", Q_ARG(QStringList, params));
}

void MainWindow::applySettings()
{
    const Settings &s = m_store.settings;
    for (auto it = m_chrome.begin(); it != m_chrome.end(); ++it)
        it.value()->setVisible(s.shows(it.key()));
    for (auto it = m_footer.begin(); it != m_footer.end(); ++it)
        it.value()->setVisible(s.shows(it.key()));
    for (const char *label : {"workspaceName", "sessionName", "sessionContext"}) // the pill names the session itself
        m_chrome.value(QLatin1String(label))->setVisible(s.shows(QLatin1String(label)) && !s.shows(QStringLiteral("recentSessions")));
    QFont sideFont = QApplication::font();
    if (s.sidebarFontSize > 0)
        sideFont.setPointSizeF(s.sidebarFontSize);
    m_tree->setFont(sideFont);
    QFont paletteFont = QApplication::font();
    if (s.interfaceFontSize > 0)
        paletteFont.setPointSizeF(s.interfaceFontSize);
    m_palette->setFont(paletteFont);
    m_tree->doItemsLayout(); // the density changes row heights
    m_tree->viewport()->update();
    applyGlass();
    const QString look = QStringList{s.theme, s.fontFamily, QString::number(s.fontSize), s.cursorStyle, s.cursorBlink, QString::number(s.windowTransparency)}
                             .join(QLatin1Char('\n'));
    if (look != m_appliedAppearance) {
        m_appliedAppearance = look;
        for (KParts::ReadOnlyPart *part : parts())
            applyAppearance(part);
        refreshPageThemes();
    }
    if (property("elisConfigDir").isValid() && property("elisConfigDir").toString() != configDir())
        loadConfig(); // a new config directory reloads both files
}

void MainWindow::applyGlass()
{
    const Settings &s = m_store.settings;
    const bool clear = s.windowTransparency > 0;
    // one translucent surface, painted by the window under its menus and toolbars; the side views let it through
    // instead of filling their own. Text, and the widgets that float over the terminal, keep the solid app palette.
    const QList<QAbstractScrollArea *> views = m_filePanel->findChildren<QAbstractScrollArea *>() << m_tree;
    for (QAbstractScrollArea *view : views)
        view->viewport()->setAutoFillBackground(!clear);
    update();
    if (windowHandle())
        KWindowEffects::enableBlurBehind(windowHandle(), clear && s.windowBlur);
}

bool MainWindow::appCommand(const QString &cmd, const QString &sessionId, const QJsonObject &args, QJsonObject *result, QString *error)
{
    if (cmd.startsWith(QLatin1String("session.overlay.")) || cmd.startsWith(QLatin1String("session.hud.")))
        return overlayCommand(cmd, sessionId, args, result, error);
    if (cmd == QLatin1String("dashboard"))
        return dashboardCommand(args, result, error);
#ifdef ELIS_HAS_WEBENGINE
    if (cmd == QLatin1String("browser.clear"))
        return PageOverlay::clearPersistentStore(sessionId, args, error);
    if (cmd == QLatin1String("session.page") || cmd == QLatin1String("session.companion.page"))
        return addPageRow(cmd == QLatin1String("session.companion.page"), sessionId, args, result, error);
#endif
    bool handled = false;
    if (const bool done = uiCommand(cmd, sessionId, args, result, error, &handled); handled)
        return done;
    auto diagnostics = [](const QList<KeymapDiagnostic> &list) {
        QJsonArray out;
        for (const auto &d : list)
            out << QJsonObject{{"line", d.line}, {"message", d.message}};
        return out;
    };
    if (cmd == QLatin1String("keymap.reload") || cmd == QLatin1String("hooks.reload")) {
        *result = {{"count", cmd == QLatin1String("keymap.reload") ? reloadKeymap() : reloadHooks()}};
        return true;
    }
    if (cmd == QLatin1String("hooks.list")) {
        *result = {{"hooks", m_hooks->list()}};
        return true;
    }
    if (cmd == QLatin1String("keymap.list")) {
        auto spell = [](const QList<QKeySequence> &keys) {
            QStringList out;
            for (const auto &k : keys)
                out << k.toString(QKeySequence::PortableText);
            return out;
        };
        QJsonArray actions, commands, menu;
        for (auto it = m_keymap.bindings.begin(); it != m_keymap.bindings.end(); ++it) {
            const QStringList keys = spell(m_actions.value(it.key())->shortcuts());
            QJsonObject row{{"name", it.key()}, {"chord", keys.value(0)}};
            if (keys.size() > 1)
                row.insert("alternates", QJsonArray::fromStringList(keys.mid(1)));
            if (m_keymap.raw.contains(it.key()))
                row.insert("marked", true);
            actions << row;
        }
        for (const CustomCommand &c : std::as_const(m_keymap.commands)) {
            QJsonObject row{{"name", c.name}, {"shortcut", c.keys.join(QLatin1Char('|'))}, {"command", c.command}, {"repeats", false},
                            {"errorHud", c.errorHud}, {"errorPosition", c.errorPosition}};
            if (!c.errorPane.isEmpty())
                row.insert("errorPane", c.errorPane);
            commands << row;
        }
        for (QMenu *m : menuBar()->findChildren<QMenu *>())
            for (QAction *a : m->actions())
                if (!a->shortcut().isEmpty())
                    menu << QJsonObject{{"title", a->text().remove(QLatin1Char('&'))}, {"chord", a->shortcut().toString(QKeySequence::PortableText)},
                                        {"enabled", a->isEnabled()}};
        *result = {{"keymap", QJsonObject{{"path", configDir() + QStringLiteral("/keymap.conf")},
                                          {"actions", actions},
                                          {"commands", commands},
                                          {"diagnostics", diagnostics(m_keymap.diagnostics)},
                                          {"menu", menu}}}};
        return true;
    }
    if (cmd == QLatin1String("keymap.run")) {
        const QString name = args.value("name").toString();
        bool known = false;
        for (const CustomCommand &c : std::as_const(m_keymap.commands))
            known |= c.name == name;
        if (!known)
            return *error = QStringLiteral("no custom command named '%1'").arg(name), false;
        runCustomCommand(name, sessionId);
        *result = {{"id", sessionId}};
        return true;
    }
    if (cmd == QLatin1String("theme.list")) {
        *result = {{"themes", QJsonArray::fromStringList(themes())}};
        if (!m_store.settings.theme.isEmpty())
            result->insert("theme", m_store.settings.theme); // absent: the Konsole profile's own scheme
        return true;
    }
    if (cmd == QLatin1String("theme.set")) {
        const QString name = args.value("name").toString();
        if (!name.isEmpty() && !themes().contains(name))
            return *error = QStringLiteral("unknown theme: %1").arg(name), false;
        Settings s = m_store.settings;
        s.theme = name;
        m_store.setSettings(s);
        *result = name.isEmpty() ? QJsonObject{} : QJsonObject{{"theme", name}};
        return true;
    }
    *error = QStringLiteral("unknown command '%1'").arg(cmd);
    return false;
}
