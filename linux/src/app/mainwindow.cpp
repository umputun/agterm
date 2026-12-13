#include "mainwindow.h"
#include "assistantview.h"
#include "detectedlaunchers.h"

#include "cipanel.h"
#include "filepanel.h"
#include "help.h"
#include "hooks.h"
#include "konsoleprivate.h"
#include "launcher.h"
#include "transcript.h"
#include "library.h"
#include "zmx.h"
#include "palette.h"
#include "paneleadcover.h"
#ifdef ELIS_HAS_WEBENGINE
#include "pageoverlay.h"
#endif
#include "restore.h"
#include "paths.h"
#include "phone.h"
#include "sidebar.h"
#include "store.h"

#include <KActionCollection>
#include <KNotification>
#include <KParts/PartLoader>
#include <KParts/ReadOnlyPart>
#include <kde_terminal_interface.h>

#include <QAction>
#include <QApplication>
#include <QButtonGroup>
#include <QCheckBox>
#include <QCloseEvent>
#include <QComboBox>
#include <QDBusConnection>
#include <QDialog>
#include <QDialogButtonBox>
#include <QDir>
#include <QDirIterator>
#include <QFileDialog>
#include <QFileInfo>
#include <QFormLayout>
#include <QHBoxLayout>
#include <QInputDialog>
#include <QJsonArray>
#include <QJsonDocument>
#include <QKeyEvent>
#include <QLabel>
#include <QLineEdit>
#include <QMenu>
#include <QMenuBar>
#include <QMessageBox>
#include <QMouseEvent>
#include <QPainter>
#include <QProcess>
#include <QSet>
#include <QPushButton>
#include <QSaveFile>
#include <QSplitter>
#include <QScreen>
#include <QSplitterHandle>
#include <QStackedLayout>
#include <QStackedWidget>
#include <QWheelEvent>
#include <QWindow>
#include <QUuid>
#include <QStatusBar>
#include <QThreadPool>
#include <QToolBar>
#include <QToolButton>
#include <QVBoxLayout>

#include <csignal>
#include <memory>

// A very light wash of the shown session's background tint over the terminal, so panels tell apart by colour.
// Not in the stack's layout: it covers the whole stack and lets every mouse event through to the terminal.
// elis's chrome glyphs: the text colour, dimmed as its title-bar and footer buttons are
static QColor chromeInk()
{
    QColor c = QApplication::palette().color(QPalette::WindowText);
    c.setAlphaF(0.58);
    return c;
}

class TintWash : public QWidget
{
public:
    explicit TintWash(QWidget *over)
        : QWidget(over)
    {
        setAttribute(Qt::WA_TransparentForMouseEvents);
        setFocusPolicy(Qt::NoFocus);
        over->installEventFilter(this);
        hide();
    }
    void setColor(QColor c)
    {
        if (c.isValid())
            c.setAlpha(7);
        if (c != m_color)
            update();
        m_color = c;
        setVisible(c.isValid());
        raise(); // above a page the stack just added or showed
    }

protected:
    bool eventFilter(QObject *, QEvent *e) override
    {
        if (e->type() == QEvent::Resize)
            setGeometry(parentWidget()->rect());
        return false;
    }
    void paintEvent(QPaintEvent *) override { QPainter(this).fillRect(rect(), m_color); }

private:
    QColor m_color;
};

// elis's title-bar session switcher: one line naming the shown session, centred in the title strip, opening the
// session palette. The context truncates first, then the workspace breadcrumb drops whole.
class SessionPill : public QAbstractButton
{
public:
    SessionPill()
    {
        setFocusPolicy(Qt::NoFocus);
        setSizePolicy(QSizePolicy::Maximum, QSizePolicy::Fixed);
        setAccessibleName(tr("Session switcher"));
    }
    void set(const QString &agent, const QString &workspace, const QString &session, const QString &context, const QString &hint)
    {
        m_agent = agent, m_workspace = workspace, m_session = session, m_context = context, m_hint = hint;
        updateGeometry();
        update();
    }
    QSize sizeHint() const override
    {
        const qreal w = pad * 2 + logo + gap + QFontMetricsF(bold()).horizontalAdvance(m_session) + parts(m_workspace, m_context, m_hint);
        return QSize(qMin(472, qCeil(w)), 28);
    }
    QSize minimumSizeHint() const override { return QSize(160, 28); }

protected:
    void enterEvent(QEnterEvent *e) override { update(), QAbstractButton::enterEvent(e); }
    void leaveEvent(QEvent *e) override { update(), QAbstractButton::leaveEvent(e); }
    void paintEvent(QPaintEvent *) override
    {
        QPainter p(this);
        p.setRenderHint(QPainter::Antialiasing);
        // the application palette, as the sidebar and chrome glyphs: a style may give toolbar children a header palette
        const QColor ink = QApplication::palette().color(QPalette::WindowText);
        auto faded = [&](qreal a) { QColor c = ink; c.setAlphaF(a); return c; };
        const QRectF box = QRectF(rect()).adjusted(0.5, 0.5, -0.5, -0.5);
        p.setPen(QPen(faded(0.10), 1));
        p.setBrush(faded(underMouse() && isEnabled() ? 0.12 : 0.07));
        p.drawRoundedRect(box, 9, 9);
        const QFontMetricsF fm(font()), bm(bold()), sm(small());
        // the line is centred in the pill; what does not fit goes context first, then the workspace
        qreal room = width() - pad * 2;
        const qreal fixed = logo + gap + (m_hint.isEmpty() ? 0 : gap + sm.horizontalAdvance(m_hint));
        const QString ws = m_workspace.isEmpty() ? QString() : m_workspace + QStringLiteral(" ›");
        const bool showWs = !ws.isEmpty() && fixed + fm.horizontalAdvance(ws) + gap + bm.horizontalAdvance(m_session) <= room;
        const qreal wsW = showWs ? fm.horizontalAdvance(ws) + gap : 0;
        const QString name = bm.elidedText(m_session, Qt::ElideRight, qMax<qreal>(0, room - fixed - wsW));
        const qreal nameW = bm.horizontalAdvance(name);
        const qreal ctxRoom = room - fixed - wsW - nameW - gap;
        const QString ctx = m_context.isEmpty() || ctxRoom < 40 ? QString() : fm.elidedText(m_context, Qt::ElideRight, ctxRoom);
        const qreal used = fixed + wsW + nameW + (ctx.isEmpty() ? 0 : gap + fm.horizontalAdvance(ctx));
        qreal x = pad + (room - used) / 2;
        const qreal cy = height() / 2.0;
        const QIcon icon = m_agent == QLatin1String("elis") ? QIcon(QStringLiteral(":/elis.png")) : launcherIcon(m_agent, faded(0.7)); // elis: the chat
        p.drawPixmap(QRectF(x, cy - logo / 2, logo, logo).toRect(), icon.pixmap(int(logo)));
        x += logo + gap;
        auto text = [&](const QString &t, const QFont &f, const QColor &c) {
            p.setFont(f);
            p.setPen(c);
            const qreal w = QFontMetricsF(f).horizontalAdvance(t);
            p.drawText(QRectF(x, 0, w + 1, height()), Qt::AlignVCenter | Qt::AlignLeft, t);
            x += w + gap;
        };
        if (showWs)
            text(ws, font(), faded(0.58));
        if (!name.isEmpty())
            text(name, bold(), ink);
        if (!ctx.isEmpty())
            text(ctx, font(), faded(0.58));
        if (!m_hint.isEmpty())
            text(m_hint, small(), faded(isEnabled() ? 0.36 : 0.2));
    }

private:
    static constexpr qreal pad = 12, gap = 9, logo = 14;
    QFont bold() const
    {
        QFont f = font();
        f.setWeight(QFont::DemiBold);
        return f;
    }
    QFont small() const
    {
        QFont f = font();
        f.setPointSizeF(f.pointSizeF() * 0.85);
        return f;
    }
    qreal parts(const QString &ws, const QString &ctx, const QString &hint) const
    {
        const QFontMetricsF fm(font());
        return (ws.isEmpty() ? 0 : gap + fm.horizontalAdvance(ws + QStringLiteral(" ›"))) + (ctx.isEmpty() ? 0 : gap + fm.horizontalAdvance(ctx))
            + (hint.isEmpty() ? 0 : gap + QFontMetricsF(small()).horizontalAdvance(hint));
    }
    QString m_agent, m_workspace, m_session, m_context, m_hint;
};

// A live pane's shell runs under its zmx daemon, behind the attach client Konsole started; Konsole sees only the
// client. Its `elisZmx` property is the pane identity the daemon is named by.
static int shellPid(KParts::ReadOnlyPart *part)
{
    auto *t = qobject_cast<TerminalInterface *>(part);
    if (!t)
        return -1;
    const QString zmx = part->property("elisZmx").toString();
    return zmx.isEmpty() ? t->terminalProcessId() : Zmx::shellPid(stateDir(), zmx);
}

static QStringList procArgv(int pid)
{
    if (pid <= 0)
        return {};
    QFile f(QStringLiteral("/proc/%1/cmdline").arg(pid));
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split(QChar(0), Qt::SkipEmptyParts) : QStringList();
}

// a session started with --command (or a surviving zmx daemon running one) has no interactive shell prompt
static bool isCommandPane(const Session *s, int shell)
{
    if (s && !s->command.isEmpty())
        return true;
    const QStringList argv = procArgv(shell);
    return !argv.isEmpty() && !isInteractiveShell(argv);
}

// a foreground job ignoring SIGHUP (nohup, a trap) must not outlive its closed pane; a live pane's kill ends its own
static void endForegroundJob(KParts::ReadOnlyPart *part)
{
    if (!part || !part->property("elisZmx").toString().isEmpty())
        return;
    const int shell = shellPid(part), job = Zmx::foregroundPid(shell);
    if (job > 0 && job != shell)
        QTimer::singleShot(2000, [job] { ::kill(-job, SIGKILL); }); // the hangup first, as a closed terminal sends
}

// Konsole::Session is owned by Konsole's session manager, not the part; it registers on the
// in-process bus as /Sessions/N, and the shell pid ties it to the part.
static QObject *sessionOf(KParts::ReadOnlyPart *part)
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

// A deleted part closes its session from its view's destructor, and the session outlives the view until a later
// pass: output the client wrote meanwhile (a demoted zmx client's ESC[16t) then crashes Konsole, which reads the
// view's font. Closed first, the session ends with its view and the part deletes itself.
void retirePart(KParts::ReadOnlyPart *part)
{
    if (!part)
        return;
    QObject *session = sessionOf(part);
    if (!session || !QMetaObject::invokeMethod(session, "close"))
        part->deleteLater();
}

static int foregroundPid(KParts::ReadOnlyPart *part)
{
    auto *t = qobject_cast<TerminalInterface *>(part);
    if (!t)
        return -1;
    return part->property("elisZmx").toString().isEmpty() ? t->foregroundProcessId() : Zmx::foregroundPid(shellPid(part));
}

QWidget *terminalDisplay(KParts::ReadOnlyPart *part)
{
    if (part)
        for (QWidget *w : part->widget()->findChildren<QWidget *>())
            if (w->inherits("Konsole::TerminalDisplay"))
                return w;
    return nullptr;
}


// The part exposes no font API and its zoom actions live only in Konsole's main window, so this drives
// the display's own Ctrl+wheel zoom, one point per notch.
// Konsole adds every notch to the angle earlier scrolling left over, so a notch can move nothing or several points;
// only three unchanged in a row mean its 6 pt floor or zoom being off.
// shortcut: a profile with MouseWheelZoomEnabled=false, or a plain wheel scroll in the last second, makes this a no-op;
// upgrade if the part grows a font API
void zoomFontTo(QWidget *display, double points)
{
    for (int guard = 0, still = 0; display && guard < 200 && still < 3; ++guard) {
        const double now = display->font().pointSizeF();
        if (qAbs(now - points) < 0.5)
            return;
        const QPointF at(4, 4);
        QWheelEvent wheel(at, display->mapToGlobal(at), {}, QPoint(0, now < points ? 120 : -120), Qt::NoButton, Qt::ControlModifier,
                          Qt::NoScrollPhase, false);
        QApplication::sendEvent(display, &wheel);
        still = display->font().pointSizeF() == now ? still + 1 : 0;
    }
}

PartBridge::PartBridge(MainWindow *window, Store &store, const QString &id, QObject *parent)
    : QObject(parent), m_window(window), m_store(store), m_id(id)
{
}

void PartBridge::currentDirectoryChanged(const QString &dir)
{
    m_store.setCwd(m_id, dir);
}

void PartBridge::overrideShortcut(QKeyEvent *event, bool &override)
{
    // Konsole's part presets override = true (the terminal keeps every key); false hands ours to the window
    if (m_window->isOwnShortcut(event))
        override = false;
}

MainWindow::MainWindow(Store &store, const QString &statePath)
    : m_store(store), m_statePath(statePath)
{
    m_tree = new Sidebar(store);
    new CiLine(store, m_tree, [this](const Session &s) { return workingCwd(s, s.cwd); }, this);

    // footer: new workspace and new session on the left, the workspace filter and the flagged view on the right, as elis's sidebar bar
    auto footerButton = [](const QString &glyph, const QString &tip) {
        auto *b = new QToolButton;
        if (!glyph.isEmpty())
            b->setIcon(chromeIcon(glyph, chromeInk()));
        b->setIconSize(QSize(20, 20));
        b->setToolTip(tip);
        b->setAccessibleName(tip);
        b->setAutoRaise(true);
        b->setFocusPolicy(Qt::NoFocus);
        return b;
    };
    m_events = new EventSource(store, this);
    m_hooks = new HookRunner(this);
    m_hooks->socket = socketPath();
    m_hooks->pathPrefix = QCoreApplication::applicationDirPath();
    connect(m_events, &EventSource::event, m_hooks, &HookRunner::fire);
    connect(m_hooks, &HookRunner::failed, this, [this](const QString &hook, const QString &message) { notifyFailure(tr("Hook failed"), hook + QStringLiteral(": ") + message); });
    auto *newSessionButton = footerButton(QStringLiteral("session-plus"), tr("New Session"));
    connect(newSessionButton, &QToolButton::clicked, this, [this] { newSession(currentWorkspace()); });
    auto *newWorkspaceButton = footerButton(QStringLiteral("workspace-stack"), tr("New Workspace"));
    connect(newWorkspaceButton, &QToolButton::clicked, this, &MainWindow::newWorkspace);
    m_flagButton = footerButton(QStringLiteral("flag-lucide"), tr("Flagged Sessions"));
    m_flagButton->setCheckable(true);
    connect(m_flagButton, &QToolButton::toggled, this, [this](bool on) {
        m_tree->setFlaggedView(on);
        m_actions.value(QStringLiteral("toggle_flagged_view"))->setChecked(on);
        m_saveTimer.start();
    });
    auto *footer = new QHBoxLayout;
    footer->setContentsMargins(10, 6, 10, 6);
    footer->setSpacing(2);
    footer->addWidget(newWorkspaceButton);
    footer->addWidget(newSessionButton);
    footer->addStretch(1);
    m_filterButton = footerButton({}, tr("Toggle Workspace Filter"));
    connect(m_filterButton, &QToolButton::clicked, this, [this] { m_store.setFilter(!m_store.focusEnabled); });
    footer->addWidget(m_filterButton);
    footer->addWidget(m_flagButton);
    m_footer = {{QStringLiteral("newSession"), newSessionButton}, {QStringLiteral("newWorkspace"), newWorkspaceButton},
                {QStringLiteral("focusFilter"), m_filterButton}, {QStringLiteral("flaggedView"), m_flagButton}};

    m_sidebarPanel = new QWidget;
    auto *side = new QVBoxLayout(m_sidebarPanel);
    side->setContentsMargins(0, 0, 0, 0); // flush with the content beside it, or its top edge steps
    side->setSpacing(0);
    side->addWidget(m_tree, 1);
    auto *hairline = new QFrame; // elis's footer rule: the text colour at 10%
    hairline->setFixedHeight(1);
    hairline->setAutoFillBackground(true);
    QPalette rule = hairline->palette();
    QColor line = rule.color(QPalette::WindowText);
    line.setAlphaF(0.10);
    rule.setColor(QPalette::Window, line);
    hairline->setPalette(rule);
    side->addWidget(hairline);
    side->addLayout(footer);

    m_stack = new QStackedWidget;
    m_empty = new QWidget;
    m_stack->addWidget(m_empty);
    m_assistantView = new AssistantView(*this, store);
    m_stack->addWidget(m_assistantView);
    connect(m_assistantView, &AssistantView::changed, m_tree, &Sidebar::rebuild);
    m_wash = new TintWash(m_stack);

    m_split = new QSplitter;
    m_split->setChildrenCollapsible(false);
    m_filePanel = new FilePanel;
    m_filePanel->setMinimumWidth(160);
    m_filePanel->setMaximumWidth(560);
    m_filePanel->hide();
    connect(m_filePanel, &FilePanel::companionRequested, this, [this](const QString &dir) {
        if (m_store.session(m_store.selected))
            m_store.select(m_store.addCompanion(m_store.selected, {}, dir));
    });
    m_split->addWidget(m_sidebarPanel);
    m_split->addWidget(m_filePanel); // elis's file panel sits right of the sidebar
    m_split->addWidget(m_stack);
    m_split->setStretchFactor(2, 1);
    m_split->setSizes({230, 240, 970});
    connect(m_split, &QSplitter::splitterMoved, this, [this] {
        if (!m_filePanel->isHidden() && m_split->sizes().value(1) > 0) {
            m_filePanelWidth = m_split->sizes().value(1); // a dragged divider is the new width
            m_saveTimer.start();
        }
    });
    m_sidebarPanel->setMinimumWidth(160);
    setCentralWidget(m_split);
    // an alpha surface from the start, so Settings can make the backgrounds see-through without recreating the window
    setAttribute(Qt::WA_TranslucentBackground);
    resize(1200, 760);
    // messages only: an idle status bar would be chrome elis doesn't have
    statusBar()->hide();
    connect(statusBar(), &QStatusBar::messageChanged, statusBar(), [this](const QString &m) { statusBar()->setVisible(!m.isEmpty()); });

    createMenus();

    // title strip: elis's title bar in the window's own toolbar row. The panel toggles, the session pill centred
    // (or, with the pill hidden, the plain workspace / session / context labels), the pane buttons on the right.
    auto *strip = new QToolBar;
    strip->setObjectName(QStringLiteral("titleStrip"));
    strip->setMovable(false);
    strip->setFloatable(false);
    strip->setIconSize(QSize(20, 20)); // chromeIcon draws its 15-point glyph inside a 20-point box
    strip->toggleViewAction()->setVisible(false);
    // a plain button, not the checkable menu action: elis's toggle never renders pressed
    const QColor ink = chromeInk();
    m_chrome.insert(QStringLiteral("filePanel"), strip->addAction(chromeIcon(QStringLiteral("filepanel"), ink), tr("Toggle File Panel"),
                                                                  m_actions.value(QStringLiteral("toggle_file_panel")), &QAction::trigger));
    m_chrome.insert(QStringLiteral("sidebarToggle"), strip->addAction(chromeIcon(QStringLiteral("sidebar"), ink), tr("Toggle Sidebar"), m_sidebarAction, &QAction::trigger));
    m_workspaceLabel = new QLabel;
    m_workspaceLabel->setContentsMargins(6, 0, 0, 0);
    m_workspaceLabel->setForegroundRole(QPalette::PlaceholderText);
    m_chrome.insert(QStringLiteral("workspaceName"), strip->addWidget(m_workspaceLabel));
    m_title = new QLabel;
    QFont tf = m_title->font();
    tf.setWeight(QFont::DemiBold);
    m_title->setFont(tf);
    m_title->setContentsMargins(6, 0, 0, 0);
    m_chrome.insert(QStringLiteral("sessionName"), strip->addWidget(m_title));
    m_context = new QLabel;
    m_context->setContentsMargins(10, 0, 0, 0);
    m_context->setForegroundRole(QPalette::PlaceholderText);
    m_chrome.insert(QStringLiteral("sessionContext"), strip->addWidget(m_context));
    auto spacer = [] {
        auto *w = new QWidget;
        w->setSizePolicy(QSizePolicy::Expanding, QSizePolicy::Preferred);
        return w;
    };
    strip->addWidget(spacer());
    auto *pill = new SessionPill;
    pill->setToolTip(tr("Session switcher"));
    connect(pill, &QAbstractButton::clicked, m_actions.value(QStringLiteral("session_palette")), &QAction::trigger);
    m_pill = pill;
    m_recentAction = strip->addWidget(pill);
    m_chrome.insert(QStringLiteral("recentSessions"), m_recentAction);
    strip->addWidget(spacer());
    m_chrome.insert(QStringLiteral("split"),
                    strip->addAction(chromeIcon(QStringLiteral("split"), ink), tr("Split"), m_actions.value(QStringLiteral("toggle_split")), &QAction::trigger));
    m_chrome.insert(QStringLiteral("dashboard"), strip->addAction(chromeIcon(QStringLiteral("dashboard"), ink), tr("Dashboard"), m_actions.value(QStringLiteral("dashboard")),
                                                                  &QAction::trigger));
    m_chrome.insert(QStringLiteral("customCommands"), strip->addAction(QIcon::fromTheme(QStringLiteral("overflow-menu")), tr("Custom Commands"),
                                                                       this, &MainWindow::customCommandPalette));
    addToolBar(Qt::TopToolBarArea, strip);
    m_strip = strip;

    m_saveTimer.setSingleShot(true);
    m_saveTimer.setInterval(500);
    connect(&m_saveTimer, &QTimer::timeout, this, &MainWindow::save);
    m_agentTimer.setInterval(2000);
    connect(&m_agentTimer, &QTimer::timeout, this, &MainWindow::sampleAgents);
    m_agentTimer.start();
    m_dashBlink.setInterval(600);
    connect(&m_dashBlink, &QTimer::timeout, this, [this] {
        m_dashBlinkOn = !m_dashBlinkOn;
        refreshDashboard();
    });

    connect(&m_store, &Store::changed, this, [this] {
        syncChrome();
        m_tree->rebuild();
        showSelected();
        m_saveTimer.start();
    });
    connect(&m_store, &Store::titleChanged, this, [this] {
        m_tree->rebuild();
        showSelected();
    });
    connect(&m_store, &Store::sessionAdded, this, &MainWindow::createTerminal);
    connect(&m_store, &Store::sessionRemoved, this, [this](const QString &id) {
        m_sessions.remove(id);
        forgetOverlays(id);
        dashboardForget(id); // its panes go back home first, so they die with the view
        // taken first, so the parts dying with their view are not mistaken for shells that exited
        if (Panes p = m_panes.take(id); p.view) {
            QStringList daemons; // a deleted session's daemons go with it; a closed window's stay
            for (KParts::ReadOnlyPart *part : {p.main, p.right})
                if (part && !part->property("elisZmx").toString().isEmpty())
                    daemons << part->property("elisZmx").toString();
            endForegroundJob(p.main);
            endForegroundJob(p.right);
            // only once the view is gone: a client that ends first has Konsole queue its display's deletion, and the
            // page's teardown then destroys that display under its half-deleted container (SIGSEGV in toggleActionsBasedOnState)
            connect(p.view, &QObject::destroyed, [dir = stateDir(), daemons] { Zmx::kill(dir, daemons); });
            // nor before its parts: a session torn down with the page outlives its view and parses what its client
            // writes on the way out (OSC 112); closed first, with its daemon still up, the client leaves silently
            auto left = std::make_shared<int>(0);
            for (KParts::ReadOnlyPart *part : {p.main, p.right})
                if (part && ++*left)
                    connect(part, &QObject::destroyed, p.view, [view = p.view, left] {
                        if (--*left == 0)
                            view->deleteLater();
                    });
            retirePart(p.main);
            retirePart(p.right);
            if (*left == 0)
                p.view->deleteLater();
        }
    });
    connect(&m_store, &Store::selectionChanged, this, &MainWindow::showSelected);
    connect(&m_store, &Store::paneLayoutChanged, this, &MainWindow::applyLayout);
    connect(&m_store, &Store::notified, this, [this](const QString &id, const QString &title, const QString &body) {
        const Session *s = m_store.session(id);
        if (!s || (isActiveWindow() && id == m_store.selected))
            return; // already in front of you
        m_store.setUnseen(id, s->unseen + 1); // counted whatever the badge setting: tree read-back keeps it
        const Settings &st = m_store.settings;
        if (st.dockBounce != QLatin1String("off"))
            QApplication::alert(this, st.dockBounce == QLatin1String("once") ? 1500 : 0);
        if (!st.notificationsEnabled)
            return;
        playSound(st.notificationSoundName);
        auto *n = new KNotification(QStringLiteral("notification"), KNotification::CloseOnTimeout);
        n->setComponentName(QStringLiteral("plasma_workspace")); // KNotification::event's standard notification, without a notifyrc of our own
        n->setTitle(title.isEmpty() ? s->displayName() : title);
        n->setText(body);
        n->setIconName(QStringLiteral("elis"));
        connect(n->addDefaultAction(tr("Show")), &KNotificationAction::activated, this, [this, id] {
            m_store.select(id); // the banner brings the window forward on the session that raised it
            show();
            raise();
            activateWindow();
        });
        n->sendEvent();
    });
    connect(&m_store, &Store::swapRequested, this, &MainWindow::swapPanes);
    connect(m_tree, &QTreeWidget::currentItemChanged, this, [this](QTreeWidgetItem *item) {
        if (item && item->data(0, SidebarRole::Kind).toInt() == SidebarRole::SessionRow)
            m_store.select(item->data(0, SidebarRole::Id).toString());
    });
    connect(m_tree, &Sidebar::assistantRequested, this, &MainWindow::showAssistant);
    connect(m_tree, &QTreeWidget::customContextMenuRequested, this, &MainWindow::sidebarMenu);
    connect(m_tree, &Sidebar::launcherMenuRequested, this, &MainWindow::launcherMenu);
    connect(m_tree, &Sidebar::repeatRequested, this, [this](const QString &ws) { launch(m_store.settings.lastLauncher, ws); });
    connect(m_tree, &Sidebar::renameRequested, this, [this](const QString &kind, const QString &id, const QString &name) {
        if (kind == QLatin1String("session"))
            renameSessionAndAgent(m_store, *this, id, name);
        else
            m_store.renameWorkspace(id, name);
        m_tree->rebuild();
    });
    connect(m_tree, &Sidebar::foldersDropped, this, [this](const QString &ws, const QStringList &dirs) {
        const QString target = m_store.workspace(ws) ? ws : currentWorkspace();
        QString last;
        for (const auto &d : dirs)
            last = m_store.addSession(target, {}, d);
        m_store.select(last);
    });
    connect(&m_store, &Store::settingsChanged, this, &MainWindow::applySettings);
    m_idle.start();
    m_followTimer.setInterval(1000);
    connect(&m_followTimer, &QTimer::timeout, this, [this] { autoFollowTick(m_idle.elapsed()); });
    m_followTimer.start();
    connect(m_tree, &Sidebar::editFlaggedRequested, this, &MainWindow::editFlaggedSessions);
    connect(m_tree, &Sidebar::closeRequested, this, [this](const QString &id) { closeSessions({id}); });
    connect(&m_store, &Store::selectionChanged, this, [this](const QString &id) {
        if (const Session *s = m_store.session(id); s && s->status == QLatin1String("blocked"))
            m_followShown.insert(id);
    });
    connect(&m_store, &Store::statusChanged, this, [this](const QString &id, const QString &status) {
        trackBlocked(id, status);
        if (status == QLatin1String("blocked"))
            playSound(m_store.settings.blockedStatusSoundName);
    });
    connect(PhoneRelay::instance(), &PhoneRelay::phoneEvent, this, [this](const QString &kind, const QJsonObject &payload) {
        if (kind != QLatin1String("phone.claimed") && kind != QLatin1String("phone.released"))
            return;
        const QString paneId = payload.value(QLatin1String("paneID")).toString();
        if (paneId.isEmpty())
            return;
        for (const Panes &p : std::as_const(m_panes))
            for (KParts::ReadOnlyPart *part : {p.main, p.right})
                if (part && part->property("elisPaneId").toString() == paneId)
                    if (auto *cover = part->widget()->findChild<PaneLeadCover *>())
                        cover->apply(Zmx::lead(part->property("elisZmx").toString()));
    });
    for (auto it = m_actions.begin(); it != m_actions.end(); ++it) {
        QStringList keys;
        for (const QKeySequence &k : it.value()->shortcuts())
            keys << k.toString(QKeySequence::PortableText);
        m_defaultKeys.insert(it.key(), keys);
    }
    qApp->installEventFilter(this);
    DetectedLaunchers::instance()->refresh();
    applySettings();
}

QAction *MainWindow::action(const QString &name, const QString &text, const QString &icon, const QKeySequence &key, std::function<void()> slot)
{
    auto *a = new QAction(QIcon::fromTheme(icon), text, this);
    a->setShortcut(key);
    a->setShortcutContext(Qt::WindowShortcut); // each window has its own copy; application-wide copies would be ambiguous
    connect(a, &QAction::triggered, this, slot);
    addAction(a); // shortcuts work with the menu bar hidden
    m_actions.insert(name, a);
    return a;
}

void MainWindow::createMenus()
{
    // elis's ⌘ is Ctrl+Shift here (Konsole's convention), ⌘⇧ and ⌘⌃ are Ctrl+Alt+Shift, ⌥ is Alt, ⌃ is Ctrl
    auto *file = menuBar()->addMenu(tr("&File"));
    file->addAction(action(QStringLiteral("new_session"), tr("New Session"), QStringLiteral("tab-new"), QKeySequence(QStringLiteral("Ctrl+Shift+N")),
                           [this] { newSession(currentWorkspace()); }));
    file->addAction(action(QStringLiteral("new_workspace"), tr("New Workspace…"), QStringLiteral("list-add"),
                           QKeySequence(QStringLiteral("Ctrl+Alt+Shift+N")), [this] { newWorkspace(); }));
    file->addAction(action(QStringLiteral("open_directory"), tr("Open Directory…"), QStringLiteral("folder-open"),
                           QKeySequence(QStringLiteral("Ctrl+Shift+O")), [this] { openDirectory(); }));
    file->addSeparator();
    // ⌥⌘N would be Ctrl+Alt+Shift+N, which is ⌘⇧N (New Workspace) here, so New Window takes Ctrl+Alt+N
    file->addAction(action(QStringLiteral("new_window"), tr("New Window"), QStringLiteral("window-new"), QKeySequence(QStringLiteral("Ctrl+Alt+N")), [this] {
        if (library)
            library->newWindow({});
    }));
    QMenu *openWindow = file->addMenu(QIcon::fromTheme(QStringLiteral("window")), tr("Open Window"));
    connect(openWindow, &QMenu::aboutToShow, this, [this, openWindow] {
        openWindow->clear();
        if (library)
            for (const auto &e : library->entries()) {
                QAction *a = openWindow->addAction(e.name, this, [this, id = e.id] { library->select(id); });
                a->setCheckable(true);
                a->setChecked(e.open);
            }
    });
    file->addAction(action(QStringLiteral("rename_window"), tr("Rename Window…"), QStringLiteral("edit-rename"), {}, [this] {
        bool ok = false;
        const QString name = library ? askName(tr("Rename Window"), &ok) : QString();
        if (ok && !name.trimmed().isEmpty())
            library->rename(windowId, name.trimmed());
    }));
    file->addAction(action(QStringLiteral("delete_window"), tr("Delete Window"), QStringLiteral("edit-delete"), {}, [this] {
        QString error;
        const int n = int(m_store.allSessions().size());
        if (!library
            || (n > 0 && QMessageBox::question(this, tr("Delete Window"), tr("Delete this window and close its %n session(s)?", nullptr, n)) != QMessageBox::Yes))
            return;
        if (!library->remove(windowId, &error))
            statusBar()->showMessage(error, 3000);
    }));
    file->addSeparator();
    file->addAction(action(QStringLiteral("close_session"), tr("Close Session"), QStringLiteral("tab-close"), QKeySequence(QStringLiteral("Ctrl+Shift+W")),
                           [this] {
                               // the ⌘W ladder, topmost first: the dashboard, the session's HUD or shown cover, the
                               // focused pane's, then zoom, which here only hides the chrome around them, then the session
                               if (m_dashboard)
                                   return closeDashboard();
                               if (closeFrontCover(m_store.selected))
                                   return;
                               m_zoomed ? toggleZoom() : closeSessions({m_store.selected});
                           }));
    // ⌘Z: the newest close inside its grace comes back with its shells; enabled only then, so Redo keeps the chord otherwise
    QAction *undo = action(QStringLiteral("undo_close"), tr("Reopen Closed Item"), QStringLiteral("edit-undo"),
                           QKeySequence(QStringLiteral("Ctrl+Shift+Z")), [this] { m_store.undoClose(); });
    undo->setEnabled(false);
    file->addAction(undo);
    file->addAction(action(QStringLiteral("reopen_recent"), tr("Reopen Last Closed Item"), QStringLiteral("edit-undo"),
                           QKeySequence(QStringLiteral("Ctrl+Alt+Shift+T")), [this] {
                               if (m_store.reopenClosed().isEmpty())
                                   statusBar()->showMessage(tr("Nothing to reopen"), 2000);
                           }));
    file->addSeparator();
    file->addAction(action(QStringLiteral("edit_keymap"), tr("Edit Keymap…"), QStringLiteral("document-edit"), {},
                           [this] { editConfigFile(configDir() + QStringLiteral("/keymap.conf")); }));
    file->addAction(action(QStringLiteral("reload_keymap"), tr("Reload Keymap"), QStringLiteral("view-refresh"), {}, [this] { reloadKeymap(); }));
    file->addAction(action(QStringLiteral("edit_hooks"), tr("Edit Hooks…"), QStringLiteral("document-edit"), {},
                           [this] { editConfigFile(configDir() + QStringLiteral("/hooks.conf")); }));
    file->addAction(action(QStringLiteral("reload_hooks"), tr("Reload Hooks"), QStringLiteral("view-refresh"), {}, [this] { reloadHooks(); }));
    file->addSeparator();
    file->addAction(action(QStringLiteral("quit"), tr("Quit"), QStringLiteral("application-exit"), QKeySequence(QStringLiteral("Ctrl+Shift+Q")),
                           [this] { library ? library->quit() : void(close()); }));

    auto *session = menuBar()->addMenu(tr("&Session"));
    session->addAction(action(QStringLiteral("rename_session"), tr("Rename Session"), QStringLiteral("edit-rename"), {}, [this] {
        if (QTreeWidgetItem *item = m_tree->currentItem())
            m_tree->editItem(item);
    }));
    session->addAction(action(QStringLiteral("duplicate_session"), tr("Duplicate Session"), QStringLiteral("edit-copy"), {}, [this] {
        if (m_store.session(m_store.selected))
            m_store.select(m_store.duplicateSession(m_store.selected, liveCwd(m_store.selected)));
    }));
    session->addAction(action(QStringLiteral("new_companion"), tr("New Companion"), QStringLiteral("list-add"), {},
                              [this] { newCompanion(m_store.selected); }));
    session->addAction(action(QStringLiteral("duplicate_companion"), tr("Duplicate as Companion"), QStringLiteral("edit-copy"), {}, [this] {
        if (m_store.session(m_store.selected))
            duplicateCompanion(m_store.selected);
    }));
    QAction *restoreSize = action(QStringLiteral("restore_terminal_size"), tr("Restore Terminal Size"), QStringLiteral("view-restore"), {},
                                  [this] { restoreTerminalSize(m_store.selected); });
    restoreSize->setToolTip(tr("Give the terminal back the window's size after a phone's Fit to phone"));
    session->addAction(restoreSize);
    connect(session, &QMenu::aboutToShow, restoreSize, [this, restoreSize] { restoreSize->setEnabled(hasPhoneGrid(m_store.selected)); });
    session->addAction(action(QStringLiteral("clear_status"), tr("Clear Status"), QStringLiteral("edit-clear"), {},
                              [this] { m_store.setStatus(m_store.selected, QStringLiteral("idle")); }));
    session->addAction(action(QStringLiteral("toggle_flag"), tr("Flag"), QStringLiteral("flag"), QKeySequence(QStringLiteral("Ctrl+Alt+Shift+F")), [this] {
        if (const Session *s = m_store.session(m_store.selected))
            m_store.setFlag(s->id, !s->flagged);
    }));
    // palette-only, as in elis: "Tint Session: Red" … "Tint Session: None" for the active session
    QStringList tints;
    for (const TintSwatch &c : Store::tintPalette())
        tints << c.name;
    for (const QString &c : tints + QStringList{QString()})
        action(QStringLiteral("tint_session_") + (c.isEmpty() ? QStringLiteral("none") : c),
               tr("Tint Session: %1").arg(c.isEmpty() ? tr("None") : c.left(1).toUpper() + c.mid(1)), {}, {},
               [this, c] { m_store.setTint(m_store.selected, c); });

    auto *view = menuBar()->addMenu(tr("&View"));
    m_sidebarAction = action(QStringLiteral("toggle_sidebar"), tr("Show Sidebar"), QStringLiteral("sidebar-show-symbolic"),
                             QKeySequence(QStringLiteral("Ctrl+Alt+Shift+S")), [this] {
                                 m_sidebarPanel->setVisible(m_sidebarAction->isChecked());
                                 m_saveTimer.start();
                             });
    m_sidebarAction->setCheckable(true);
    m_sidebarAction->setChecked(true);
    m_sidebarAction->setToolTip(tr("Toggle Sidebar"));
    view->addAction(m_sidebarAction);
    view->addAction(action(QStringLiteral("toggle_file_panel"), tr("Show File Panel"), QStringLiteral("folder"),
                           QKeySequence(QStringLiteral("Ctrl+Alt+Shift+E")), [this] { QString e; filePanel(QStringLiteral("toggle"), 0, &e); }));
    auto *flagged = action(QStringLiteral("toggle_flagged_view"), tr("Flagged Sessions"), QStringLiteral("flag"), {},
                           [this] { m_flagButton->setChecked(m_actions.value(QStringLiteral("toggle_flagged_view"))->isChecked()); });
    flagged->setCheckable(true);
    view->addAction(flagged);
    view->addAction(action(QStringLiteral("focus_workspace"), tr("Focus Workspace"), {}, {}, [this] {
        QString e;
        if (const QString ws = m_store.resolveWorkspace({}, &e); !ws.isEmpty())
            m_store.focusWorkspace(ws, QStringLiteral("toggle"));
    }));
    view->addAction(action(QStringLiteral("toggle_workspace_filter"), tr("Toggle Workspace Filter"), {}, {},
                           [this] { m_store.setFilter(!m_store.focusEnabled); }));
    view->addAction(action(QStringLiteral("clear_focus"), tr("Clear Focus"), {}, {}, [this] {
        for (const QString &id : QStringList(m_store.focused))
            m_store.focusWorkspace(id, QStringLiteral("off"));
    }));
    view->addAction(action(QStringLiteral("edit_flagged"), tr("Edit Flagged Sessions…"), {}, {}, [this] { editFlaggedSessions(); }));
    view->addAction(action(QStringLiteral("edit_focused"), tr("Edit Focused Workspaces…"), {}, {}, [this] { editFocusedWorkspaces(); }));
    view->addAction(action(QStringLiteral("toggle_menubar"), tr("Show Menu Bar"), QStringLiteral("show-menu"), QKeySequence(QStringLiteral("Ctrl+Shift+M")),
                           [this] { menuBar()->setVisible(!menuBar()->isVisible()); }));
    view->addAction(action(QStringLiteral("toggle_overlay"), tr("Hide Overlays"), {}, QKeySequence(QStringLiteral("Ctrl+Alt+Shift+J")),
                           [this] { toggleOverlays(); }));
    view->addSeparator();
    view->addAction(action(QStringLiteral("toggle_split"), tr("Split"), {}, QKeySequence(QStringLiteral("Ctrl+Shift+D")),
                           [this] { m_store.toggleSplit(m_store.selected, QStringLiteral("vertical")); }));
    view->addAction(action(QStringLiteral("toggle_horizontal_split"), tr("Split Horizontally"), {}, QKeySequence(QStringLiteral("Ctrl+Alt+Shift+D")),
                           [this] { m_store.toggleSplit(m_store.selected, QStringLiteral("horizontal")); }));
    view->addAction(action(QStringLiteral("swap_panes"), tr("Swap Panes"), {}, {}, [this] { swapPanes(m_store.selected); }));
    view->addAction(action(QStringLiteral("close_split"), tr("Close Split"), {}, {}, [this] {
        if (const Session *s = m_store.session(m_store.selected); s && s->hasSplit)
            m_store.setSplit(s->id, false, false, s->splitAxis);
    }));
    view->addAction(action(QStringLiteral("focus_left_pane"), tr("Focus Left Pane"), {}, QKeySequence(QStringLiteral("Ctrl+Alt+Shift+Left")),
                           [this] { focusPane(false); }));
    view->addAction(action(QStringLiteral("focus_right_pane"), tr("Focus Right Pane"), {}, QKeySequence(QStringLiteral("Ctrl+Alt+Shift+Right")),
                           [this] { focusPane(true); }));
    view->addSeparator();
    // ⌘+ ⌘− ⌘0; the shifted forms are what Ctrl+Shift with = - 0 produce on most layouts
    auto fontAction = [this, view](const QString &name, const QString &text, const QString &op, QList<QKeySequence> keys) {
        QAction *a = action(name, text, {}, keys.first(), [this, op] {
            QString e;
#ifdef ELIS_HAS_WEBENGINE
            for (QWidget *w = QApplication::focusWidget(); w; w = w->parentWidget())
                if (qobject_cast<PageOverlay *>(w)) // the page the keys are in, whichever pane holds it
                    return void(PageOverlay::stepZoom(op == QLatin1String("inc") ? QStringLiteral("increase_font_size:1")
                                                      : op == QLatin1String("dec") ? QStringLiteral("decrease_font_size:1")
                                                                                   : QStringLiteral("reset_font_size")));
#endif
            if (m_store.session(m_store.selected))
                font(m_store.selected, QStringLiteral("main"), op, &e);
        });
        a->setShortcuts(keys);
        view->addAction(a);
    };
    fontAction(QStringLiteral("increase_font_size"), tr("Increase Font Size"), QStringLiteral("inc"),
               {QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_Plus), QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_Equal), QKeySequence(Qt::CTRL | Qt::Key_Plus)});
    fontAction(QStringLiteral("decrease_font_size"), tr("Decrease Font Size"), QStringLiteral("dec"),
               {QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_Minus), QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_Underscore),
                QKeySequence(Qt::CTRL | Qt::Key_Underscore)});
    fontAction(QStringLiteral("reset_font_size"), tr("Reset Font Size"), QStringLiteral("reset"),
               {QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_0), QKeySequence(Qt::CTRL | Qt::SHIFT | Qt::Key_ParenRight),
                QKeySequence(Qt::CTRL | Qt::Key_ParenRight)});
    view->addSeparator();
    view->addAction(action(QStringLiteral("toggle_terminal_zoom"), tr("Terminal Zoom"), QStringLiteral("zoom-fit-best"),
                           QKeySequence(QStringLiteral("Ctrl+Alt+Shift+Return")), [this] { toggleZoom(); }));
    view->addAction(action(QStringLiteral("select_theme"), tr("Select Theme…"), QStringLiteral("color-management"), {}, [this] { selectTheme(); }));
    view->addAction(action(QStringLiteral("toggle_fullscreen"), tr("Full Screen"), QStringLiteral("view-fullscreen"), QKeySequence(QStringLiteral("F11")),
                           [this] { setWindowState(windowState() ^ Qt::WindowFullScreen); }));

    auto *nav = menuBar()->addMenu(tr("&Navigate"));
    m_palette = new Palette(this);
    m_palette->settings = &m_store.settings;
    m_palette->blinkAlpha = [this] { return m_tree->blinkAlpha(); };
    auto sessionDetail = [](const Session &s) {
        const QString name = s.displayName();
        const QString title = s.title.trimmed();
        if (!title.isEmpty() && title != name)
            return title;
        const QString home = QDir::homePath(); // ~ for home, as elis's switcher abbreviates it
        return s.cwd == home || s.cwd.startsWith(home + QLatin1Char('/')) ? QLatin1Char('~') + s.cwd.mid(home.size()) : s.cwd;
    };
    auto sessionRow = [sessionDetail](const Session &s, const QString &ws, std::function<void()> run) {
        const QString st = s.status == QLatin1String("idle") ? QString() : s.status;
        return Palette::Item{s.displayName(), sessionDetail(s), std::move(run), true, {}, s.id,
                             !s.page.isEmpty() ? QStringLiteral("page") : s.agent.isEmpty() ? QStringLiteral("terminal") : s.agent, ws, st, !st.isEmpty() && s.blink, true};
    };
    auto sessionItems = [this, sessionDetail](bool byRecency) {
        QList<Palette::Item> items;
        QList<Session *> all = m_store.navigableSessions(); // the palettes stay inside the flagged view or the filter
        if (byRecency) {
            std::stable_sort(all.begin(), all.end(), [this](Session *a, Session *b) {
                const qsizetype ia = m_store.recent.indexOf(a->id), ib = m_store.recent.indexOf(b->id);
                return (ia < 0 ? 1 << 30 : ia) < (ib < 0 ? 1 << 30 : ib);
            });
        } else {
            std::stable_sort(all.begin(), all.end(), [](Session *a, Session *b) { return a->displayName().compare(b->displayName(), Qt::CaseInsensitive) < 0; });
        }
        for (Session *s : all) {
            const QString st = s->status == QLatin1String("idle") ? QString() : s->status;
            items.append({s->displayName(), m_store.workspaceOf(s->id)->name + QStringLiteral(" · ") + sessionDetail(*s),
                          [this, id = s->id] { m_store.select(id); m_store.markVisited(id); }, true, {}, s->id, {}, {}, st, !st.isEmpty() && s->blink, false});
        }
        return items;
    };
    nav->addAction(action(QStringLiteral("show_assistant"), tr("Show Elis"), QStringLiteral("elis"), {}, [this] { showAssistant(); }));
    nav->addAction(action(QStringLiteral("session_palette"), tr("Go to Session…"), QStringLiteral("search"), QKeySequence(QStringLiteral("Ctrl+P")),
                          [this, sessionRow] {
                              // elis's switcher: Needs you across open windows, then Recent, then Recently closed
                              struct Att {
                                  int rank, mru;
                                  QString winId, winName;
                                  Store *store;
                                  Session *session;
                              };
                              QList<Att> attention;
                              bool multiWindow = false;
                              auto collectAttention = [&](const QString &winId, const QString &winName, Store *st) {
                                  for (Session *s : st->allSessions()) {
                                      if (s->status == QLatin1String("idle"))
                                          continue;
                                      const int rank = s->status == QLatin1String("blocked") ? 0 : s->status == QLatin1String("active") ? 1 : 2;
                                      const qsizetype mru = st->recent.indexOf(s->id);
                                      attention.append({rank, mru < 0 ? 1 << 30 : int(mru), winId, winName, st, s});
                                  }
                              };
                              if (library) {
                                  int openCount = 0;
                                  for (const auto &e : library->entries())
                                      if (e.open && e.store)
                                          ++openCount, collectAttention(e.id, e.name, e.store);
                                  multiWindow = openCount > 1;
                              } else {
                                  collectAttention(windowId, {}, &m_store);
                              }
                              std::stable_sort(attention.begin(), attention.end(), [](const Att &a, const Att &b) {
                                  return a.rank != b.rank ? a.rank < b.rank : a.mru < b.mru;
                              });
                              QList<Palette::Item> needsYou, recent, closed, search;
                              QSet<QString> listed;
                              for (const Att &a : std::as_const(attention)) {
                                  if (a.store == &m_store)
                                      listed.insert(a.session->id);
                                  const Workspace *w = a.store->workspaceOf(a.session->id);
                                  const QString wsName = w ? w->name : QString();
                                  const QString wsCol = multiWindow ? a.winName + QStringLiteral(" · ") + wsName : wsName;
                                  needsYou.append(sessionRow(*a.session, wsCol, [this, winId = a.winId, sid = a.session->id] {
                                      if (library) {
                                          library->select(winId);
                                          for (const auto &e : library->entries())
                                              if (e.id == winId && e.store) {
                                                  e.store->select(sid);
                                                  e.store->markVisited(sid);
                                              }
                                      } else {
                                          m_store.select(sid);
                                          m_store.markVisited(sid);
                                      }
                                  }));
                              }
                              QList<Session *> navSessions = m_store.navigableSessions();
                              QList<Session *> byMru = navSessions;
                              std::stable_sort(byMru.begin(), byMru.end(), [this](Session *a, Session *b) {
                                  const qsizetype ia = m_store.recent.indexOf(a->id), ib = m_store.recent.indexOf(b->id);
                                  return (ia < 0 ? 1 << 30 : ia) < (ib < 0 ? 1 << 30 : ib);
                              });
                              for (Session *s : std::as_const(byMru)) {
                                  if (s->id == m_store.selected || listed.contains(s->id))
                                      continue;
                                  const Workspace *w = m_store.workspaceOf(s->id);
                                  recent.append(sessionRow(*s, w ? w->name : QString(), [this, id = s->id] { m_store.select(id); }));
                                  if (recent.size() >= 10)
                                      break;
                              }
                              for (const auto &c : m_store.closed.mid(0, 15)) {
                                  const Workspace *w = m_store.workspace(c.workspaceId);
                                  closed.append({c.title, w ? w->name : QString(), [this, id = c.id] { m_store.reopenClosed(id); }, true, {}, c.id,
                                                 c.resume.isEmpty() ? QStringLiteral("terminal") : QStringLiteral("claude"), {}, {}, false, true});
                              }
                              for (Session *s : std::as_const(navSessions)) {
                                  const Workspace *w = m_store.workspaceOf(s->id);
                                  search.append(sessionRow(*s, w ? w->name : QString(), [this, id = s->id] { m_store.select(id); m_store.markVisited(id); }));
                              }
                              search.append(closed);
                              m_palette->anchor = m_pill;
                              m_palette->open(tr("Jump to a session"),
                                              {{tr("Needs you"), needsYou}, {tr("Recent"), recent}, {tr("Recently closed"), closed}},
                                              tr("Sessions"), search);
                          }));
    nav->addAction(action(QStringLiteral("command_palette"), tr("Action Palette…"), QStringLiteral("run-build"), QKeySequence(QStringLiteral("Ctrl+Shift+P")), [this] {
        QList<Palette::Item> items;
        for (QAction *a : actions())
            if (!a->text().isEmpty() && a != m_actions.value(QStringLiteral("command_palette")))
                items.append({a->text().remove(QLatin1Char('&')).remove(QStringLiteral("…")),
                              (a->property("elisCustom").toBool() ? tr("custom") + QStringLiteral("  ") : QString()) + a->shortcut().toString(QKeySequence::NativeText),
                              [a] { a->trigger(); }, a->isEnabled()});
        m_palette->open(tr("Run an action…"), items);
    }));
    // ⌃⇧O; Ctrl+Shift+O is ⌘O (Open Directory) here, so the Shift becomes Alt
    nav->addAction(action(QStringLiteral("custom_command_palette"), tr("Custom Commands…"), QStringLiteral("system-run"), QKeySequence(QStringLiteral("Ctrl+Alt+O")),
                          [this] { customCommandPalette(); }));
    nav->addAction(action(QStringLiteral("mru_switcher"), tr("Switch to Recent Session"), {}, QKeySequence(QStringLiteral("Ctrl+Tab")), [this, sessionItems] {
        // the switcher's first row is the shown session, so a tap flips to the next; with none shown (the Elis chat) the
        // first row is the session it replaced, and a tap returns there
        m_palette->switching() ? m_palette->step(1) : m_palette->open({}, sessionItems(true), true, {}, m_store.selected.isEmpty() ? 0 : -1);
    }));
    nav->addAction(action(QStringLiteral("mru_switcher_back"), tr("Switch to Recent Session (Reverse)"), {}, QKeySequence(QStringLiteral("Ctrl+Shift+Backtab")),
                          [this, sessionItems] {
                              if (!m_palette->switching())
                                  m_palette->open({}, sessionItems(true), true, {}, m_store.selected.isEmpty() ? 0 : -1);
                              m_palette->step(-1);
                          }));
    nav->addAction(action(QStringLiteral("dashboard"), tr("Dashboard"), QStringLiteral("view-grid"), QKeySequence(QStringLiteral("Ctrl+Alt+Shift+G")),
                          [this] { toggleDashboard(); }));
    nav->addSeparator();
    nav->addAction(action(QStringLiteral("previous_session"), tr("Previous Session"), QStringLiteral("go-up"),
                          QKeySequence(QStringLiteral("Ctrl+Alt+Shift+Up")), [this] { go(QStringLiteral("prev")); }));
    nav->addAction(action(QStringLiteral("next_session"), tr("Next Session"), QStringLiteral("go-down"),
                          QKeySequence(QStringLiteral("Ctrl+Alt+Shift+Down")), [this] { go(QStringLiteral("next")); }));
    nav->addAction(action(QStringLiteral("previous_attention_session"), tr("Previous Attention Session"), QStringLiteral("go-up-skip"),
                          QKeySequence(QStringLiteral("Ctrl+Alt+Up")), [this] { go(QStringLiteral("prev-attention")); }));
    nav->addAction(action(QStringLiteral("next_attention_session"), tr("Next Attention Session"), QStringLiteral("go-down-skip"),
                          QKeySequence(QStringLiteral("Ctrl+Alt+Down")), [this] { go(QStringLiteral("next-attention")); }));
    nav->addAction(action(QStringLiteral("previous_window"), tr("Previous Window"), {}, {}, [this] {
        QString e;
        if (library && !library->go(-1, &e))
            statusBar()->showMessage(e, 2000);
    }));
    nav->addAction(action(QStringLiteral("next_window"), tr("Next Window"), {}, {}, [this] {
        QString e;
        if (library && !library->go(1, &e))
            statusBar()->showMessage(e, 2000);
    }));
    nav->addAction(action(QStringLiteral("first_session"), tr("First Session"), QStringLiteral("go-top"), {}, [this] { go(QStringLiteral("first")); }));
    nav->addAction(action(QStringLiteral("last_session"), tr("Last Session"), QStringLiteral("go-bottom"), {}, [this] { go(QStringLiteral("last")); }));

    auto *settings = menuBar()->addMenu(tr("Se&ttings"));
    settings->addAction(action(QStringLiteral("settings"), tr("Configure Elis…"), QStringLiteral("configure"), QKeySequence(QStringLiteral("Ctrl+Shift+,")),
                               [this] { showSettings(); }));
    settings->addAction(action(QStringLiteral("edit_profile"), tr("Edit Current Profile…"), QStringLiteral("document-edit"), {},
                               [this] { profileDialog("showEditCurrentProfileDialog"); }));
    settings->addAction(action(QStringLiteral("manage_profiles"), tr("Manage Profiles…"), QStringLiteral("configure-shortcuts"), {},
                               [this] { profileDialog("showManageProfilesDialog"); }));
    settings->addAction(action(QStringLiteral("connect_phone"), tr("Connect a Phone…"), QStringLiteral("smartphone"), {}, [this] { showPhoneDialog(this); }));
    addHelpMenu(menuBar()->addMenu(tr("&Help")));
}

bool MainWindow::isOwnShortcut(QKeyEvent *event) const
{
    static const QSet<int> modifierKeys{Qt::Key_Control, Qt::Key_Shift, Qt::Key_Alt, Qt::Key_Meta, Qt::Key_AltGr, Qt::Key_Super_L, Qt::Key_Super_R};
    if (modifierKeys.contains(event->key()))
        return false;
    // a leader sequence (ctrl+a>g): the window claims every key while some binding still partially matches
    QList<QKeyCombination> chords = m_chordPrefix;
    chords << event->keyCombination();
    const auto none = QKeyCombination::fromCombined(0);
    const QKeySequence seq(chords[0], chords.value(1, none), chords.value(2, none), chords.value(3, none));
    bool partial = false;
    for (const QAction *a : actions())
        if (a->isEnabled())
            for (const QKeySequence &k : a->shortcuts()) {
                const auto m = seq.matches(k); // Partial: seq is a prefix of k
                if (m == QKeySequence::ExactMatch) {
                    m_chordPrefix.clear();
                    return true;
                }
                partial |= m == QKeySequence::PartialMatch;
            }
    if (partial && chords.size() < 4) {
        m_chordPrefix = chords;
        return true;
    }
    if (!std::exchange(m_chordPrefix, {}).isEmpty())
        return isOwnShortcut(event); // the sequence broke off: this key on its own
    return false;
}

void MainWindow::setSocketStatus(bool ok, const QString &error)
{
    if (!ok)
        statusBar()->showMessage(tr("Control socket unavailable: %1").arg(error));
}

void MainWindow::restore(const QJsonObject &window)
{
    // read once at launch, as master; the starter lists the multiplexers a re-run cannot bring back
    const QString denylist = configDir() + QStringLiteral("/restore-denylist.conf");
    if (!QFile::exists(denylist) && QDir().mkpath(configDir()))
        if (QFile f(denylist); f.open(QIODevice::WriteOnly))
            f.write(Restore::starterDenylist);
    if (QFile f(denylist); f.open(QIODevice::ReadOnly))
        m_denylist = Restore::parseDenylist(QString::fromUtf8(f.readAll()));
    for (auto *s : m_store.allSessions())
        createTerminal(s->id);
    restoreGeometry(QByteArray::fromBase64(window.value("geometry").toString().toLatin1()));
    m_split->restoreState(QByteArray::fromBase64(window.value("splitter").toString().toLatin1()));
    for (const auto &v : window.value("collapsed").toArray())
        m_store.collapsed.insert(v.toString());
    m_sidebarAction->setChecked(window.value("sidebar").toBool(true));
    m_sidebarPanel->setVisible(m_sidebarAction->isChecked());
    m_flagButton->setChecked(window.value("flaggedView").toBool(false));
    m_filePanelWidth = qBound(160, window.value("filePanelWidth").toInt(240), 560);
    m_filePanel->setVisible(window.value("filePanel").toBool(false));
    applyFilePanelWidth();
    syncChrome();
    m_tree->rebuild();
    showSelected();
}

KParts::ReadOnlyPart *MainWindow::spawnPart(const QString &id, const QString &pane, const QString &cwd, const QString &command, QWidget *parent,
                                            const QStringList &env, bool takeover, bool claim)
{
    auto result = KParts::PartLoader::instantiatePart<KParts::ReadOnlyPart>(KPluginMetaData(QStringLiteral("kf6/parts/konsolepart")), parent, this);
    if (!result) {
        statusBar()->showMessage(tr("Cannot load the Konsole part: %1").arg(result.errorString));
        return nullptr;
    }
    KParts::ReadOnlyPart *part = result.plugin;
    auto *bridge = new PartBridge(this, m_store, id, part);
    connect(part, SIGNAL(currentDirectoryChanged(QString)), bridge, SLOT(currentDirectoryChanged(QString)));
    connect(part, SIGNAL(overrideShortcut(QKeyEvent *, bool &)), bridge, SLOT(overrideShortcut(QKeyEvent *, bool &)));
    if (pane == QLatin1String("main"))
        // the OSC itself names the session; the caption is the fallback for a Konsole whose emulation we cannot reach
        connect(part, &KParts::Part::setWindowCaption, this, [this, id, part](const QString &title) { paneTitle(id, part, title); });
    // the part deletes itself when its shell exits
    connect(part, &QObject::destroyed, this, [this, id, part] {
        if (!m_quitting)
            paneExited(id, part);
    });

    const QString dir = QFileInfo(cwd).isDir() ? cwd : QDir::homePath();
    const QString appDir = QCoreApplication::applicationDirPath();
    const QString shell = qEnvironmentVariable("SHELL", QStringLiteral("/bin/bash"));
    QStringList argv{QStringLiteral("/usr/bin/env"),
                     QStringLiteral("-C"),
                     dir,
                     QStringLiteral("ELIS_SESSION_ID=") + id,
                     QStringLiteral("ELIS_WORKSPACE_ID=") + m_store.workspaceOf(id)->id,
                     QStringLiteral("ELIS_PANE=") + pane,
                     QStringLiteral("ELIS_SOCKET=") + socketPath(),
                     QStringLiteral("ELISCTL=") + appDir + QStringLiteral("/elisctl"),
                     QStringLiteral("PATH=") + appDir + QLatin1Char(':') + qEnvironmentVariable("PATH")};
    if (!windowId.isEmpty())
        argv << QStringLiteral("ELIS_WINDOW_ID=") + windowId;
    const bool shellPane = pane == QLatin1String("main") || pane == QLatin1String("right");
    Session *s = m_store.session(id);
    if (shellPane && s) { // msg.* addresses a pane by it, and a live pane's daemon is named after it
        QString &paneId = pane == QLatin1String("right") ? s->splitPaneId : s->paneId;
        if (paneId.isEmpty())
            paneId = QUuid::createUuid().toString(QUuid::WithoutBraces), m_saveTimer.start();
        part->setProperty("elisPaneId", paneId);
        argv << QStringLiteral("ELIS_PANE_ID=") + paneId;
    }
    argv << env;
    // without zmx the pane would exit at once and take its session with it, so it gets a plain shell
    if (shellPane && s && m_store.restoreModeAtLaunch == QLatin1String("live") && QFileInfo(Zmx::executable()).isExecutable()) {
        const QString paneId = part->property("elisPaneId").toString();
        // a surviving daemon ignores the payload: its shell already runs; a missing one runs it once
        const QString line = takeover || !command.isEmpty() ? QString() : m_store.takeReplay(id, pane == QLatin1String("right"), m_denylist);
        // a takeover only attaches: a daemon gone meanwhile ends the pane rather than hand back a new shell
        const Zmx::Attach a = takeover ? Zmx::attach(stateDir(), paneId, QStringLiteral("/bin/sh"), {},
                                                     QStringLiteral("printf '%s\\n' 'elis: session is gone'; exit 1"), claim, true)
                                       : Zmx::attach(stateDir(), paneId, shell, line, command, false);
        for (const QString &name : a.unset)
            argv.insert(3, name), argv.insert(3, QStringLiteral("-u")); // env's options go before its assignments
        for (auto it = a.set.begin(); it != a.set.end(); ++it)
            argv << it.key() + QLatin1Char('=') + it.value();
        argv << a.argv;
        part->setProperty("elisZmx", paneId);
        auto *cover = new PaneLeadCover(part->widget(), terminalDisplay(part), paneId, [this, id, part] { takeOver(id, part, true); },
                                        [this](QKeyEvent *e) { return isOwnShortcut(e); });
        cover->apply(Zmx::lead(paneId));
    } else {
        argv << shell;
        if (!command.isEmpty())
            argv << QStringLiteral("-c") << command;
    }
    qobject_cast<TerminalInterface *>(part)->startProgram(argv.first(), argv);
    if (QWidget *display = terminalDisplay(part)) { // the profile's font, what Settings and reset return to
        display->setProperty("elisProfileFont", display->font());
        display->setProperty("elisBaseFont", display->font().pointSizeF());
    }
#ifdef ELIS_HAS_WEBENGINE
    // Konsole links file paths only when the profile asks; the Mac always does, and links.cpp opens them as pages
    if (QObject *ks = sessionOf(part))
        KonsolePrivate::underlineFiles(ks, part);
#endif
    applyAppearance(part);
    watchTerminalNotifications(part, bridge);
    stripPartShortcuts();
    return part;
}

void MainWindow::stripPartShortcuts()
{
    // Konsole's own actions (close-session on Ctrl+Shift+W, …) would make our chords ambiguous, and an
    // ambiguous shortcut fires neither, so the window's keys win
    QSet<QKeySequence> ours;
    for (const QAction *a : actions())
        for (const QKeySequence &k : a->shortcuts())
            ours << k;
    for (KActionCollection *col : KActionCollection::allCollections())
        for (QAction *a : col->actions()) {
            QList<QKeySequence> keep = a->shortcuts();
            if (keep.removeIf([&ours](const QKeySequence &k) { return ours.contains(k); }) > 0)
                a->setShortcuts(keep);
        }
}

void MainWindow::createTerminal(const QString &id)
{
    const Session *s = m_store.session(id);
    if (!s->page.isEmpty())
        return showPageRow(id);
    Panes p;
    p.view = new QWidget;
    p.layers = new QStackedLayout(p.view);
    p.split = new QSplitter;
    p.split->setChildrenCollapsible(false);
    p.layers->addWidget(p.split);
    p.main = spawnPart(id, QStringLiteral("main"), s->cwd, s->command, p.split);
    if (s->fontSize > 0)
        zoomFontTo(terminalDisplay(p.main), s->fontSize);
    if (!p.main) {
        delete p.view;
        return;
    }
    p.split->addWidget(p.main->widget());
    connect(p.split, &QSplitter::splitterMoved, this, [this, id] {
        Session *s = m_store.session(id);
        const auto &pp = m_panes[id];
        const QList<int> sizes = pp.split->sizes();
        if (s && sizes.size() == 2 && sizes[0] + sizes[1] > 0) {
            s->splitRatio = double(sizes[0]) / (sizes[0] + sizes[1]);
            m_saveTimer.start();
        }
    });
    m_panes.insert(id, p);
    replay(id, p.main, false);
    captionFromProgram(id);
    m_stack->addWidget(p.view);
    applyLayout(id);
    prime(p.view);
}

void MainWindow::applyLayout(const QString &id)
{
    Session *s = m_store.session(id);
    if (!s || !m_panes.contains(id))
        return;
    Panes &p = m_panes[id];
    if (s->hasSplit && !p.right) {
        const QString cwd = !s->splitCwd.isEmpty() ? s->splitCwd : liveCwd(id).isEmpty() ? s->cwd : liveCwd(id);
        p.right = spawnPart(id, QStringLiteral("right"), cwd, std::exchange(s->splitCommand, {}), p.split);
        s->splitCwd.clear();
        if (s->splitFontSize > 0)
            zoomFontTo(terminalDisplay(p.right), s->splitFontSize);
        if (p.right) {
            p.split->addWidget(p.right->widget());
            replay(id, p.right, true);
        }
        p.split->handle(1)->installEventFilter(this); // double-click resets an even split
        p.split->handle(1)->setProperty("elisSession", id);
    } else if (!s->hasSplit && p.right) {
        auto *right = std::exchange(p.right, nullptr);
        if (const QString zmx = right->property("elisZmx").toString(); !zmx.isEmpty())
            Zmx::kill(stateDir(), {zmx});
        endForegroundJob(right);
        delete right; // closes the split shell whatever it runs
        s->splitPaneId.clear(); // a split opened again is a new pane
    }
    p.split->setOrientation(s->splitAxis == QLatin1String("horizontal") ? Qt::Vertical : Qt::Horizontal);
    if (p.right) {
        p.right->widget()->setVisible(s->splitVisible);
        const int total = 10000;
        p.split->setSizes({int(total * s->splitRatio), total - int(total * s->splitRatio)});
    }
    p.layers->setCurrentWidget(p.split);
    if (QWidget *target = coverWidget(id); target && id == m_store.selected && isActiveWindow())
        target->setFocus();
    layoutOverlays(id);
}

void MainWindow::paneExited(const QString &id, KParts::ReadOnlyPart *part)
{
    if (!m_panes.contains(id))
        return;
    Panes &p = m_panes[id];
    if (!m_store.session(id)) { // closed and inside its undo grace: an undo brings back what is left
        p.main = p.main == part ? nullptr : p.main;
        p.right = p.right == part ? nullptr : p.right;
        return;
    }
    Zmx::forget(part->property("elisZmx").toString());
    // cleared after the pointers drop the part: the store's synchronous changed() rebuilds from them
    const QString paneId = part->property("elisPaneId").toString();
    if (part == p.right) {
        p.right = nullptr;
        m_store.session(id)->splitPaneId.clear();
        m_store.setSplit(id, false, false, m_store.session(id)->splitAxis);
    } else if (part == p.main) {
        p.main = nullptr;
        m_sessions.remove(id);
        if (p.right) { // the split survivor becomes the session's only shell
            p.main = std::exchange(p.right, nullptr);
            p.main->widget()->show();
            Session *s = m_store.session(id); // its identity, and so its daemon, moves with it
            s->paneId = std::exchange(s->splitPaneId, {});
            m_store.setSplit(id, false, false, m_store.session(id)->splitAxis);
        } else if (!m_store.companionsOf(id).isEmpty() && m_respawned.value(id).msecsTo(QDateTime::currentDateTime()) > 2000) {
            // a parent with companions gets a fresh shell; one that exits again within 2 s closes the group
            m_respawned.insert(id, QDateTime::currentDateTime());
            Session *s = m_store.session(id);
            s->paneId.clear(); // a new shell, a new pane
            p.main = spawnPart(id, QStringLiteral("main"), s->cwd, {}, p.split);
            if (p.main) {
                p.split->insertWidget(0, p.main->widget());
                if (id == m_store.selected)
                    p.main->widget()->setFocus();
            }
        } else {
            m_store.removeSession(id);
        }
    }
    m_store.clearTerminalProgress(id, paneId);
    dashboardForget(id);
}

void MainWindow::leadReport(const QString &id, KParts::ReadOnlyPart *part, const QString &title)
{
    const Panes p = m_panes.value(id);
    if (part != p.main && part != p.right)
        return; // a retired part's late report
    const Zmx::Lead lead = Zmx::report(part->property("elisZmx").toString(), title);
    if (!lead.changed)
        return;
    if (auto *cover = part->widget()->findChild<PaneLeadCover *>())
        cover->apply(lead);
    if (lead.role == QLatin1String("unowned")) // the leader left: lead only if nobody claims it meanwhile
        takeOver(id, part, false);
}

// The Mac's PaneLead.reattach: taking the lead is a fresh attach in a new part, since the covered one drew output
// laid out for another grid. None of the pane's close paths run, so its program keeps its ELIS_PANE_ID.
void MainWindow::takeOver(const QString &id, KParts::ReadOnlyPart *part, bool claim)
{
    Panes &p = m_panes[id];
    const Session *s = m_store.session(id);
    const bool right = part == p.right;
    QWidget *old = part->widget();
    DashCell *cell = nullptr; // a pane the dashboard shows is taken over in its cell, as the Mac's dashboard does
    for (DashCell &c : m_dashCells)
        if (c.widget == old)
            cell = &c;
    const int at = p.split ? p.split->indexOf(old) : -1;
    if (!s || (!right && part != p.main) || (at < 0 && !cell))
        return;
    const QList<int> sizes = p.split->sizes();
    const bool focused = old->isAncestorOf(QApplication::focusWidget());
    QWidget *host = cell ? static_cast<QWidget *>(cell->frame) : p.split;
    auto *fresh = spawnPart(id, right ? QStringLiteral("right") : QStringLiteral("main"), liveCwd(id), {}, host, {}, true, claim);
    if (!fresh)
        return;
    disconnect(part, &QObject::destroyed, this, nullptr); // its client's exit is not the pane's
    (right ? p.right : p.main) = fresh;
    // the old part's size, a dashboard cell's transient one included: a cell restores the pane's own at close
    if (QWidget *d = terminalDisplay(part))
        zoomFontTo(terminalDisplay(fresh), d->font().pointSizeF());
    if (cell) {
        delete cell->frame->layout()->replaceWidget(old, fresh->widget());
        cell->widget = fresh->widget();
        fresh->widget()->show();
    } else {
        p.split->insertWidget(at, fresh->widget());
        fresh->widget()->setVisible(!old->isHidden()); // isVisible() is false for every session not shown now
        p.split->setSizes(sizes);
        prime(p.view, fresh->widget());
    }
    old->hide();
    retirePart(part); // the cover asking for this is still on the stack
    if (!right) {
        m_sessions.remove(id);
        captionFromProgram(id);
    }
    if (focused)
        fresh->widget()->setFocus();
}

void MainWindow::captionFromProgram(const QString &id)
{
    if (QObject *ks = konsoleSession(id))
        for (int context : {0, 1}) // local and remote: caption = the title the program set (%w), not "dir : process"
            QMetaObject::invokeMethod(ks, "setTabTitleFormat", Q_ARG(int, context), Q_ARG(QString, QStringLiteral("%w")));
}

void MainWindow::newCompanion(const QString &parentId)
{
    if (m_store.session(parentId))
        m_store.select(m_store.addCompanion(parentId, {}, liveCwd(parentId)));
}

bool MainWindow::font(const QString &sessionId, const QString &pane, const QString &op, QString *error)
{
#ifdef ELIS_HAS_WEBENGINE
    if (pageCovers(sessionId, pane)) { // the one app-wide page zoom, never the terminal the page hides
        PageOverlay::stepZoom(op == QLatin1String("inc") ? QStringLiteral("increase_font_size:1")
                              : op == QLatin1String("dec") ? QStringLiteral("decrease_font_size:1")
                                                           : QStringLiteral("reset_font_size"));
        return true;
    }
#endif
    const Panes p = m_panes.value(sessionId);
    QWidget *display = terminalDisplay(pane == QLatin1String("right") ? p.right : p.main);
    Session *s = m_store.session(sessionId);
    if (!display || !s) {
        *error = QStringLiteral("pane has no terminal");
        return false;
    }
    const double now = display->font().pointSizeF();
    zoomFontTo(display, op == QLatin1String("inc") ? now + 1 : op == QLatin1String("dec") ? now - 1 : display->property("elisBaseFont").toDouble());
    recordFontSizes(s);
    m_saveTimer.start();
    return true;
}

void MainWindow::recordFontSizes(Session *s) const
{
    // 0 while a pane is at its profile's size, so a profile change still reaches it after a relaunch
    auto size = [](QWidget *d) {
        return !d || d->font().pointSizeF() == d->property("elisBaseFont").toDouble() ? 0.0 : d->font().pointSizeF();
    };
    const Panes p = m_panes.value(s->id);
    if (p.main)
        s->fontSize = size(terminalDisplay(p.main));
    if (p.right)
        s->splitFontSize = size(terminalDisplay(p.right));
}

void MainWindow::duplicateCompanion(const QString &id)
{
    QString error;
    const QString copy = duplicateAsCompanion(m_store, *this, id, &error);
    copy.isEmpty() ? statusBar()->showMessage(error, 5000) : m_store.select(copy);
}

bool MainWindow::panePlan(const QString &sessionId, const QString &pane, PanePlan *out, QString *error)
{
    // a shell holding the pane gives a plain shell in its directory; anything else is run again as it was started
    const Panes p = m_panes.value(sessionId);
    auto *t = qobject_cast<TerminalInterface *>(pane == QLatin1String("right") ? p.right : p.main);
    const QString name = pane == QLatin1String("right") ? QStringLiteral("right") : QStringLiteral("left");
    KParts::ReadOnlyPart *part = pane == QLatin1String("right") ? p.right : p.main;
    if (!t || shellPid(part) <= 0) {
        *error = QStringLiteral("%1 pane is not realized; nothing was created").arg(name);
        return false;
    }
    const int shell = shellPid(part), fg = foregroundPid(part);
    const int pid = fg > 0 ? fg : shell;
    out->cwd = QFile::symLinkTarget(QStringLiteral("/proc/%1/cwd").arg(pid));
    out->command.clear();
    if (pid == shell)
        return !out->cwd.isEmpty() || (*error = QStringLiteral("%1 pane: its directory cannot be read; nothing was created").arg(name), false);
    QFile f(QStringLiteral("/proc/%1/cmdline").arg(pid));
    const QStringList argv = f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split(QChar(0), Qt::SkipEmptyParts) : QStringList();
    if (argv.isEmpty() || out->cwd.isEmpty()) {
        *error = QStringLiteral("%1 pane: the foreground program cannot be read; nothing was created").arg(name);
        return false;
    }
    // shortcut: the source session's id in the arguments is not rebound to the copy's, as master does
    QStringList quoted;
    for (QString a : argv)
        quoted << QLatin1Char('\'') + a.replace(QLatin1Char('\''), QStringLiteral("'\\''")) + QLatin1Char('\'');
    out->command = QStringLiteral("exec ") + quoted.join(QLatin1Char(' '));
    return true;
}

void MainWindow::replay(const QString &id, KParts::ReadOnlyPart *part, bool split)
{
    // typed into the login shell rather than exec'd, so the shell remains when the program ends
    // a live pane got it as its attach payload, which only a daemon the attach creates runs
    if (const QString line = m_store.takeReplay(id, split, m_denylist); !line.isEmpty() && part && part->property("elisZmx").toString().isEmpty())
        qobject_cast<TerminalInterface *>(part)->sendInput(line + QLatin1Char('\n'));
}

QStringList MainWindow::foregroundArgv(const QString &sessionId, const QString &pane)
{
    const Panes p = m_panes.value(sessionId);
    KParts::ReadOnlyPart *part = pane == QLatin1String("right") ? p.right : p.main;
    if (!part)
        return {};
    // the group leader; a pane whose program is the terminal process itself reports no foreground
    const int pid = foregroundPid(part) > 0 ? foregroundPid(part) : shellPid(part);
    QFile f(QStringLiteral("/proc/%1/cmdline").arg(pid));
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).split(QChar(0), Qt::SkipEmptyParts) : QStringList();
}

bool MainWindow::saveNow(QString *error)
{
    m_saveTimer.stop();
    return save() || (*error = QStringLiteral("cannot write %1").arg(m_statePath), false);
}

void MainWindow::swapPanes(const QString &id)
{
    if (!m_panes.value(id).right)
        return; // and no empty entry for "" (nothing selected), whose null view prime() would read
    Panes &p = m_panes[id];
    p.split->insertWidget(0, p.right->widget()); // physical positions and the primary role move together
    std::swap(p.main, p.right);
    if (Session *s = m_store.session(id)) { // each pane keeps its identity, and so its daemon, in its new role
        std::swap(s->paneId, s->splitPaneId);
        m_saveTimer.start();
    }
    m_sessions.remove(id);
}

void MainWindow::focusPane(bool right)
{
    const Panes p = m_panes.value(m_store.selected);
    KParts::ReadOnlyPart *target = right ? p.right : p.main;
    if (target && target->widget()->isVisible())
        target->widget()->setFocus();
}

void MainWindow::toggleZoom()
{
    // a view mode: everything but the terminal hides, and comes back exactly as it was
    if (m_dashboard && !m_zoomed)
        closeDashboard();
    m_zoomed = !m_zoomed;
    if (m_zoomed) {
        m_zoomRestoreSidebar = m_sidebarPanel->isVisible();
        m_zoomRestoreMenu = menuBar()->isVisible();
    }
    m_sidebarPanel->setVisible(!m_zoomed && m_zoomRestoreSidebar);
    menuBar()->setVisible(!m_zoomed && m_zoomRestoreMenu);
    m_strip->setVisible(!m_zoomed);
}

void MainWindow::applyFilePanelWidth()
{
    // the splitter would otherwise hand a newly shown panel whatever share it computes
    if (m_filePanel->isHidden())
        return;
    QList<int> sizes = m_split->sizes();
    sizes[2] = qMax(200, sizes[2] + sizes[1] - m_filePanelWidth);
    sizes[1] = m_filePanelWidth;
    m_split->setSizes(sizes);
}

bool MainWindow::filePanel(const QString &mode, int width, QString *)
{
    if (!mode.isEmpty())
        m_filePanel->setVisible(mode == QLatin1String("toggle") ? m_filePanel->isHidden() : mode == QLatin1String("show"));
    if (width > 0)
        m_filePanelWidth = qBound(160, width, 560); // elis's clamp
    applyFilePanelWidth();
    m_filePanel->setRoot(panelRoot());
    m_saveTimer.start();
    return true;
}

QJsonObject MainWindow::chromeState() const
{
    QJsonObject out{{"sidebarVisible", !m_sidebarPanel->isHidden()},
                    {"filePanelVisible", !m_filePanel->isHidden()},
                    {"filePanelWidth", m_filePanelWidth},
                    {"idleMs", m_idle.elapsed()},
                    {"phone", PhoneRelay::instance()->readback()},
                    {"launchers", QJsonArray::fromStringList(availableLaunchers())}}; // what the "+" menu offers, for the phone
    DetectedLaunchers::instance()->refresh();
    if (const qint64 follow = autoFollowMs())
        out.insert("autoFollowMs", follow);
    if (m_assistantShown)
        out.insert("assistantShown", true);
    for (const QJsonObject &extra : {dashboardState(), controlChrome()})
        for (auto it = extra.begin(); it != extra.end(); ++it)
            out.insert(it.key(), it.value());
    return out;
}

TerminalInterface *MainWindow::terminal(const QString &id) const
{
    auto *part = m_panes.value(id).main;
    return part ? qobject_cast<TerminalInterface *>(part) : nullptr;
}

QString MainWindow::workingCwd(const Session &s, const QString &fallback) const
{
    return s.agentCwd.value(s.hasSplit && m_splitFocused.value(s.id) ? s.splitPaneId : s.paneId, fallback);
}

QString MainWindow::panelRoot() const
{
    const Session *s = m_store.session(m_store.selected);
    return s ? workingCwd(*s, liveCwd(s->id)) : QString();
}

QString MainWindow::liveCwd(const QString &id) const
{
    // Konsole refreshes its own answer only for the shown pane
    const int pid = shellPid(m_panes.value(id).main);
    return pid > 0 ? QFile::symLinkTarget(QStringLiteral("/proc/%1/cwd").arg(pid)) : QString();
}

void MainWindow::prime(QWidget *page, QWidget *pane)
{
    // a never-shown terminal has no screen size, so it would read back empty; one synchronous show sizes it.
    // Marked per pane: a split added to a page shown before is still unsized.
    QWidget *mark = pane ? pane : page;
    if (!isVisible() || mark->property("primed").toBool())
        return;
    mark->setProperty("primed", true);
    QWidget *current = m_stack->currentWidget();
    m_stack->setCurrentWidget(page);
    m_stack->setCurrentWidget(current);
}

void MainWindow::paintEvent(QPaintEvent *event)
{
    // a translucent window paints no background of its own; this is the surface under the menus and toolbars
    QPainter p(this);
    p.setCompositionMode(QPainter::CompositionMode_Source);
    QColor surface = palette().color(QPalette::Window);
    surface.setAlphaF(1 - qBound(0.0, m_store.settings.windowTransparency, 90.0) / 100);
    p.fillRect(event->rect(), surface);
}

void MainWindow::showEvent(QShowEvent *event)
{
    QMainWindow::showEvent(event);
    applyGlass(); // blur asks the compositor, so it needs the native window
    for (const Panes &p : std::as_const(m_panes))
        prime(p.view);
}

void MainWindow::paneTitle(const QString &id, QObject *part, const QString &title)
{
    // a title set by a running program (an agent naming its task) renames the session; the one a shell prompt sets
    // on every line (bash's user@host: dir) does not. Konsole sends the caption lazily, often only once the next
    // command is in front, so the prompt's title is remembered to tell it apart.
    auto *p = qobject_cast<KParts::ReadOnlyPart *>(part);
    if (p && title.startsWith(QLatin1String("zmx-role;"))) // a zmx client's role report is never a title
        return leadReport(id, p, title);
    if (!p || p != m_panes.value(id).main)
        return;
    const int shell = shellPid(p), fg = Zmx::foregroundPid(shell);
    const bool commandPane = isCommandPane(m_store.session(id), shell);
    if (!commandPane && (fg <= 0 || fg == shell))
        m_shellTitle.insert(id, title);
    else if (!title.trimmed().isEmpty() && title != m_shellTitle.value(id)) {
        m_store.setTitle(id, title);
        m_titlePid.insert(id, fg > 0 ? fg : -1); // the sampler leaves a program's own title alone
        m_commandTitle.remove(id);
    }
}

void MainWindow::agentTitle(const QString &id, QObject *part, const QString &title)
{
    const Panes panes = m_panes.value(id);
    if (part && (part == panes.main || part == panes.right))
        m_store.applyTerminalTitle(id, part == panes.main ? QStringLiteral("left") : QStringLiteral("right"), title);
}

QObject *MainWindow::konsoleSession(const QString &id)
{
    if (auto cached = m_sessions.value(id))
        return cached;
    QObject *o = sessionOf(m_panes.value(id).main);
    if (o)
        m_sessions.insert(id, o);
    return o;
}

bool MainWindow::type(const QString &sessionId, const QString &pane, const QString &text, QString *error)
{
    return typeInternal(sessionId, pane, text, true, error);
}

bool MainWindow::typeSilent(const QString &sessionId, const QString &pane, const QString &text, QString *error)
{
    return typeInternal(sessionId, pane, text, false, error);
}

bool MainWindow::typeInternal(const QString &sessionId, const QString &pane, const QString &text, bool clearStatus, QString *error)
{
    KParts::ReadOnlyPart *part = panePart(sessionId, pane);
    auto *t = qobject_cast<TerminalInterface *>(part);
    if (!t) {
        *error = QStringLiteral("session has no terminal");
        return false;
    }
    // once its zmx reported a role the daemon takes the keys, acknowledged, whoever leads: a follower's are dropped
    if (const QString zmx = part->property("elisZmx").toString(); !zmx.isEmpty() && !Zmx::lead(zmx).role.isEmpty()) {
        if (!Zmx::type(stateDir(), zmx, text, error))
            return false;
    } else if (auto queued = m_typed.find(part); queued != m_typed.end()) {
        queued->append(text); // behind the Return still to come
    } else {
        writeTyped(part, text);
    }
    if (clearStatus && (text.contains(QLatin1Char('\n')) || text.contains(QLatin1Char('\r'))))
        m_store.keyPressed(sessionId, Store::Key::Submit); // injected text carrying a newline is a submit
    return true;
}

// Konsole's pty queues writes until the event loop runs, so a sleep between head and Return would still send one burst:
// the gap is a timer started once the head has had a turn to reach the pty, and the pane's later texts wait behind it
void MainWindow::writeTyped(KParts::ReadOnlyPart *part, const QString &text)
{
    QString head;
    const int gap = Zmx::pacedReturn(text, &head);
    qobject_cast<TerminalInterface *>(part)->sendInput(head);
    if (gap <= 0)
        return;
    m_typed.insert(part, {});
    ++s_returnsPending;
    QObject *key = part;
    QTimer::singleShot(0, qApp, [self = QPointer(this), pane = QPointer(part), key, gap] {
        QTimer::singleShot(gap, qApp, [self, pane, key] {
            --s_returnsPending; // also for a pane or window gone meanwhile, or every later reply would wait forever
            if (!self)
                return;
            QStringList waiting = self->m_typed.take(key);
            if (!pane)
                return;
            qobject_cast<TerminalInterface *>(pane.data())->sendInput(QStringLiteral("\r"));
            while (!waiting.isEmpty()) {
                self->writeTyped(pane, waiting.takeFirst());
                if (self->m_typed.contains(key)) {
                    self->m_typed[key] = waiting;
                    break;
                }
            }
        });
    });
}

void MainWindow::whenTyped(QObject *context, const std::function<void()> &then)
{
    if (s_returnsPending == 0)
        return then();
    QTimer::singleShot(1, context, [context, then] { whenTyped(context, then); });
}

void MainWindow::answer(QObject *context, const QJsonObject &response, const std::function<void(const QJsonObject &)> &send)
{
    const std::function<QJsonObject()> job = takeDeferred();
    if (!response.value("deferred").toBool() || !job)
        return whenTyped(context, [send, response] { send(response); });
    QThreadPool::globalInstance()->start([job, send, alive = QPointer<QObject>(context)] {
        const QJsonObject reply = job();
        QMetaObject::invokeMethod(qApp, [send, alive, reply] {
            if (alive)
                send(reply);
        });
    });
}

QJsonObject MainWindow::info(const QString &sessionId)
{
    auto *t = terminal(sessionId);
    if (!t)
        return {};
    KParts::ReadOnlyPart *part = m_panes.value(sessionId).main;
    QFile comm(QStringLiteral("/proc/%1/comm").arg(foregroundPid(part)));
    const bool live = !part->property("elisZmx").toString().isEmpty();
    return {{"pid", shellPid(part)},
            {"foreground", live && comm.open(QIODevice::ReadOnly) ? QString::fromUtf8(comm.readAll()).trimmed() : t->foregroundProcessName()},
            {"foregroundPid", foregroundPid(part)},
            {"liveCwd", liveCwd(sessionId)},
            {"profile", t->currentProfileName()}};
}

void MainWindow::showSelected()
{
    if (!m_store.selected.isEmpty())
        m_assistantShown = false; // a picked session leaves the chat
    m_tree->setAssistantSelected(m_assistantShown);
    if (m_assistantShown) {
        if (m_dashboard)
            return refreshDashboard(); // a grid opened over the chat stays until it closes, then the chat shows
        const bool entering = m_stack->currentWidget() != m_assistantView;
        m_stack->setCurrentWidget(m_assistantView);
        static_cast<TintWash *>(m_wash)->setColor({});
        if (entering)
            AssistantView::refreshAll(); // not on showEvent: a window being destroyed shows the page while its stack empties
        if (entering && !m_tree->editing())
            m_assistantView->focusComposer(); // a background window gives it the keys when next activated
        m_shownId.clear(); // the session picked next takes the focus back
        m_title->setText(QStringLiteral("Elis"));
        m_context->clear();
        m_workspaceLabel->clear();
        static_cast<SessionPill *>(m_pill)->set(QStringLiteral("elis"), {}, QStringLiteral("Elis"), {},
                                                m_actions.value(QStringLiteral("session_palette"))->shortcut().toString(QKeySequence::NativeText));
        setWindowTitle(QStringLiteral("Elis"));
        return;
    }
    if (m_dashboard) { // a status repaint keeps the grid; picking another session leaves it
        if (m_store.selected == m_shownId)
            return refreshDashboard();
        return closeDashboard();
    }
    const Session *s = m_store.session(m_store.selected);
    const Panes p = m_panes.value(m_store.selected);
    m_stack->setCurrentWidget(p.view ? p.view : m_empty);
    {
        // the session's own wash, else its workspace's
        const Workspace *w = s ? m_store.workspaceOf(s->id) : nullptr;
        auto wash = [](const Tint &t) { return tintColor(t.color); };
        const QColor own = s ? wash(s->tint) : QColor();
        static_cast<TintWash *>(m_wash)->setColor(own.isValid() ? own : w ? wash(w->tint) : QColor());
    }
    // focus moves only with the selection, so a status repaint never pulls it out of the split pane
    if (p.view && m_shownId != m_store.selected && isActiveWindow() && !m_tree->editing()) {
        if (QWidget *front = coverWidget(m_store.selected))
            front->setFocus();
    }
    m_shownId = m_store.selected;
    if (!m_filePanel->isHidden())
        m_filePanel->setRoot(panelRoot()); // no-op while the folder is unchanged
    const QString name = s ? s->displayName() : QString();
    m_title->setText(name);
    m_context->setText(s ? s->context : QString());
    // the workspace breadcrumb always shows; the Session name and Session context toggles gate their parts
    const Settings &st = m_store.settings;
    static_cast<SessionPill *>(m_pill)->set(s ? (s->page.isEmpty() ? s->agent : QStringLiteral("page")) : QString(), s ? m_store.workspaceOf(s->id)->name.trimmed() : QString(),
                                            !st.shows(QStringLiteral("sessionName")) ? QString() : s ? name : QStringLiteral("Elis"),
                                            s && st.shows(QStringLiteral("sessionContext")) ? s->context : QString(),
                                            m_actions.value(QStringLiteral("session_palette"))->shortcut().toString(QKeySequence::NativeText));
    m_workspaceLabel->setText(s ? m_store.workspaceOf(s->id)->name.left(24) + QStringLiteral("  /") : QString());
    setWindowTitle(name);
}

void MainWindow::showAssistant()
{
    if (m_dashboard)
        closeDashboard(); // the chat replaces the grid as it replaces a session
    if (!m_assistantShown) {
        m_assistantShown = true;
        if (m_store.selected.isEmpty()) {
            showSelected();
        } else {
            m_store.selected.clear(); // nothing session-scoped may act on the session hidden behind the chat
            Q_EMIT m_store.selectionChanged({});
            Q_EMIT m_store.changed();
        }
    }
    AssistantBridge::markSeen();
    AssistantView::refreshAll();
}

QList<Assistant::Window> MainWindow::assistantWindows() const
{
    return library ? library->assistantWindows() : QList<Assistant::Window>{{windowId, &m_store, const_cast<MainWindow *>(this)}};
}

QStringList MainWindow::assistantProviders() const
{
    return library ? library->assistantProviders() : QStringList();
}

DetectedLaunchers *MainWindow::assistantLaunchers() const
{
    return library ? library->launchers : DetectedLaunchers::instance();
}

QJsonObject MainWindow::assistantRequest(const QJsonObject &request)
{
    if (library)
        return library->dispatch(request);
    return Assistant::dispatch(request, assistantWindows(), {}, nullptr, [this](const QString &) { return showAssistant(), QString(); });
}

void MainWindow::goToSession(const QString &id)
{
    for (const Assistant::Window &w : assistantWindows())
        if (w.store->session(id)) {
            if (auto *window = static_cast<MainWindow *>(w.terminals); window != this && library)
                library->select(window->windowId);
            w.store->select(id);
            return;
        }
}

QString MainWindow::currentWorkspace()
{
    QString error;
    const QString ws = m_store.resolveWorkspace({}, &error);
    return ws.isEmpty() ? m_store.addWorkspace(QStringLiteral("main")) : ws;
}

void MainWindow::newSession(const QString &workspaceId)
{
    const QString ws = m_store.workspace(workspaceId) ? workspaceId : currentWorkspace();
    m_store.select(m_store.addSession(ws, {}, m_store.newSessionCwd(ws, liveCwd(m_store.selected))));
}

void MainWindow::launch(const QString &launcherId, const QString &workspaceId)
{
    const Launcher *l = launcher(launcherId);
    if (!l)
        return;
    Settings s = m_store.settings;
    s.lastLauncher = l->id;
    m_store.setSettings(s);
    newSession(workspaceId);
    if (!l->command.isEmpty()) {
        QString error;
        type(m_store.selected, QStringLiteral("left"), l->command + QLatin1Char('\n'), &error); // typed into the shell, so the shell remains when it exits
    }
}

QStringList MainWindow::availableLaunchers() const
{
    return assistantLaunchers()->ids();
}

void MainWindow::launcherMenu(const QString &workspaceId, const QPoint &globalPos)
{
    DetectedLaunchers::instance()->refresh();
    QMenu menu;
    const QColor ink = palette().color(QPalette::WindowText);
    for (const QString &id : availableLaunchers())
        if (const Launcher *l = launcher(id))
            menu.addAction(launcherIcon(id, ink), l->title, this, [this, id, workspaceId] { launch(id, workspaceId); });
    menu.exec(globalPos);
}

void MainWindow::sampleAgents()
{
    // the agent icon follows whatever runs in the foreground, typed by hand or by a script
    QHash<int, QList<int>> groups; // pgid -> pids, leader first
    for (QDirIterator it(QStringLiteral("/proc"), QDir::Dirs | QDir::NoDotAndDotDot); it.hasNext();) {
        bool numeric = false;
        const int pid = it.nextFileInfo().fileName().toInt(&numeric);
        if (!numeric)
            continue;
        QFile stat(QStringLiteral("/proc/%1/stat").arg(pid));
        if (!stat.open(QIODevice::ReadOnly))
            continue;
        const QByteArray line = stat.readAll();
        const QList<QByteArray> fields = line.mid(line.lastIndexOf(')') + 2).split(' ');
        if (fields.size() < 3)
            continue;
        const int pgid = fields[2].toInt();
        pid == pgid ? groups[pgid].prepend(pid) : groups[pgid].append(pid);
    }
    for (auto *s : m_store.allSessions()) {
        KParts::ReadOnlyPart *part = m_panes.value(s->id).main;
        const int fg = foregroundPid(part);
        if (part && !part->property("elisZmx").toString().isEmpty())
            m_store.setCwd(s->id, liveCwd(s->id)); // Konsole tracks only its own child, the attach client
        auto argvsOf = [](const QList<int> &group) {
            QList<QStringList> argvs;
            for (int pid : group) {
                QFile f(QStringLiteral("/proc/%1/cmdline").arg(pid));
                if (f.open(QIODevice::ReadOnly))
                    argvs << QString::fromUtf8(f.readAll()).split(QChar(0), Qt::SkipEmptyParts);
            }
            return argvs;
        };
        const QList<QStringList> argvs = argvsOf(groups.value(fg));
        const QString agent = agentForGroup(argvs);
        // the focused pane's agent, else the other's, and the Claude id that pane reports (the Mac's applyAgentSamples)
        struct Sample {
            QString pane, agent;
            QList<int> group;
        };
        QList<Sample> samples{{QStringLiteral("left"), agent, groups.value(fg)}};
        if (KParts::ReadOnlyPart *right = m_panes.value(s->id).right; right && s->hasSplit) {
            const QList<int> group = groups.value(foregroundPid(right));
            samples << Sample{QStringLiteral("right"), agentForGroup(argvsOf(group)), group};
        }
        const QString focused = m_splitFocused.value(s->id) ? QStringLiteral("right") : QStringLiteral("left");
        const Sample *pick = nullptr;
        for (const Sample &sample : samples)
            if (!sample.agent.isEmpty() && (!pick || sample.pane == focused))
                pick = &sample;
        m_store.setAgent(s->id, pick ? pick->agent : QString(), pick ? pick->pane : QString());
        QStringList codexPanes;
        for (const Sample &sample : samples)
            if (sample.agent == QLatin1String("codex"))
                codexPanes << sample.pane;
        m_store.setCodexPanes(s->id, codexPanes);
        QStringList agentPanes;
        for (const Sample &sample : samples)
            if (!sample.agent.isEmpty())
                agentPanes << (sample.pane == QLatin1String("right") ? s->splitPaneId : s->paneId);
        s->agentCwd.removeIf([&](const auto &it) { return !agentPanes.contains(it.key()); }); // its agent exited
        if (pick && pick->agent == QLatin1String("claude")) { // kept after claude exits: reopening the closed session resumes it
            static const QString sessions = claudeHome(qEnvironmentVariable("CLAUDE_CONFIG_DIR"), QDir::homePath()) + QStringLiteral("/sessions");
            for (int pid : pick->group)
                if (const QString line = claudeResumeLine(sessions, pid); !line.isEmpty()) {
                    s->resume = line;
                    m_store.setAgentSessionId(s->id, line.section(QLatin1Char(' '), -1));
                    break;
                }
        } else if (pick) { // another agent: its own id (agy's conversation, for Chat) or none, as Claude's no longer applies
            QString conversation;
            if (pick->agent == QLatin1String("antigravity"))
                for (int pid : pick->group)
                    if (!(conversation = antigravityConversation(QStringLiteral("/proc/%1/fd").arg(pid), antigravityHome(QDir::homePath()))).isEmpty())
                        break;
            m_store.setAgentSessionId(s->id, conversation);
        }
        const int shell = shellPid(part);
        const bool commandPane = isCommandPane(s, shell);
        const bool busy = fg > 0 && (fg != shell || commandPane);
        m_store.setBusy(s->id, busy);
        // a plain command names the session while it runs (an agent names itself); idle, the folder does
        if (busy && agent.isEmpty() && !argvs.isEmpty()) {
            const int prevTitlePid = m_titlePid.value(s->id);
            if (commandPane && prevTitlePid < 0) {
                m_titlePid.insert(s->id, fg); // paneTitle already named this command before zmx listed its pid
            } else if (fg != prevTitlePid) {
                QStringList target = argvs.first();
                for (int i = 0; i + 1 < argvs.size() && target.contains(QLatin1String("-c")); ++i)
                    target = argvs[i + 1];
                const QString name = commandTitle(target);
                m_store.setTitle(s->id, name);
                m_titlePid.insert(s->id, fg);
                m_commandTitle.insert(s->id, name);
            }
        } else if (!busy && !s->title.isEmpty()
                   // after a restart only the argv captured at quit tells a command's name from a program's title
                   && (s->title == m_commandTitle.value(s->id) || s->title == commandTitle(s->foreground))) {
            m_store.setTitle(s->id, QString());
            m_commandTitle.remove(s->id);
        }
        if (agent == QLatin1String("antigravity")) { // agy sets no terminal title; its conversation title names the session
            static const QString agyData = antigravityHome(QDir::homePath());
            for (int pid : groups.value(fg))
                if (const QString t = antigravityTitle(QStringLiteral("/proc/%1/fd").arg(pid), agyData); !t.isEmpty()) {
                    m_store.setTitle(s->id, t);
                    m_titlePid.insert(s->id, fg);
                    break;
                }
        }
    }
    if (!m_filePanel->isHidden()) // a cd in the active session moves the file panel with it
        m_filePanel->setRoot(panelRoot());
}

QString MainWindow::askName(const QString &title, bool *ok)
{
    // QInputDialog's SetMinAndMaxSize layout overrides a dialog minimum width, so widen the field instead
    QInputDialog dlg(this);
    dlg.setWindowTitle(title);
    dlg.setLabelText(tr("Name:"));
    dlg.setInputMode(QInputDialog::TextInput);
    if (auto *edit = dlg.findChild<QLineEdit *>())
        edit->setMinimumWidth(qMax(360, width() / 3));
    *ok = dlg.exec() == QDialog::Accepted;
    return dlg.textValue();
}

void MainWindow::newWorkspace()
{
    bool ok = false;
    const QString name = askName(tr("New Workspace"), &ok);
    if (ok && !name.trimmed().isEmpty())
        m_store.addWorkspace(name.trimmed());
}

void MainWindow::openDirectory()
{
    const Session *cur = m_store.session(m_store.selected);
    const QString dir = QFileDialog::getExistingDirectory(this, tr("Open Directory"), cur ? liveCwd(cur->id) : QDir::homePath());
    if (dir.isEmpty())
        return;
    const QString remembering = m_store.workspaceRemembering(dir);
    m_store.select(m_store.addSession(remembering.isEmpty() ? currentWorkspace() : remembering, {}, dir));
}

void MainWindow::closeSessions(const QStringList &ids)
{
    QStringList live;
    for (const auto &id : ids)
        if (m_store.session(id))
            live << id;
    if (live.isEmpty())
        return;
    if (m_store.settings.confirmCloseSession
        && QMessageBox::question(this, tr("Close Session"),
                                 live.size() == 1 ? tr("Close “%1”?").arg(m_store.session(live.first())->displayName())
                                                  : tr("Close %1 sessions?").arg(live.size()))
               != QMessageBox::Yes)
        return;
    if (!m_store.settings.closeUndo || !m_store.softClose(live))
        for (const auto &id : live)
            m_store.removeSession(id);
}

void MainWindow::deleteWorkspace(const QString &id)
{
    const Workspace *w = m_store.workspace(id);
    if (!w)
        return;
    if (!w->sessions.isEmpty()
        && QMessageBox::question(this, tr("Delete Workspace"), tr("Close all %1 sessions in “%2”?").arg(w->sessions.size()).arg(w->name))
               != QMessageBox::Yes)
        return;
    if (!m_store.settings.closeUndo || !m_store.softRemoveWorkspace(id))
        m_store.removeWorkspace(id);
}

void MainWindow::fillMoveMenu(QMenu *menu, const QStringList &ids)
{
    const Workspace *from = m_store.workspaceOf(ids.value(0));
    for (const auto &w : m_store.workspaces) {
        auto *a = menu->addAction(w.name, this, [this, ids, wid = w.id] {
            for (const auto &id : ids)
                m_store.moveSession(id, wid, -1);
        });
        a->setEnabled(ids.size() > 1 || !from || from->id != w.id);
    }
    menu->addSeparator();
    menu->addAction(tr("New Workspace…"), this, [this, ids] {
        bool ok = false;
        const QString name = askName(tr("New Workspace"), &ok);
        if (!ok || name.trimmed().isEmpty())
            return;
        const QString ws = m_store.addWorkspace(name.trimmed());
        for (const auto &id : ids)
            m_store.moveSession(id, ws, -1);
    });
}

void MainWindow::syncChrome()
{
    if (m_flagButton->isChecked() != m_store.flaggedView)
        m_flagButton->setChecked(m_store.flaggedView); // sidebar.mode changed it
    // the filter button is dimmed while nothing is marked: there is nothing to filter to
    const QColor ink = chromeInk();
    m_filterButton->setIcon(chromeIcon(m_store.focusEnabled ? QStringLiteral("focus-frame-fill") : QStringLiteral("focus-frame"), ink));
    m_filterButton->setEnabled(!m_store.focused.isEmpty());
    m_filterButton->setToolTip(m_store.focusEnabled ? tr("Show all workspaces") : tr("Show only focused workspaces"));
    QString e;
    m_actions.value(QStringLiteral("focus_workspace"))->setText(m_store.isSoleFocus(m_store.resolveWorkspace({}, &e)) ? tr("Unfocus Workspace") : tr("Focus Workspace"));
    m_actions.value(QStringLiteral("toggle_workspace_filter"))->setEnabled(!m_store.focused.isEmpty());
    m_actions.value(QStringLiteral("clear_focus"))->setEnabled(!m_store.focused.isEmpty());
    m_actions.value(QStringLiteral("undo_close"))->setEnabled(!m_store.pending.isEmpty());
    // filled = pane shown: no split is an empty outline, a shown split fills both, a hidden one the main pane
    const Session *front = m_store.session(m_store.selected);
    const bool across = front && front->splitAxis == QLatin1String("horizontal");
    const QString split = !front || !front->hasSplit ? QStringLiteral("split")
                          : front->splitVisible     ? (across ? QStringLiteral("splitHFilled") : QStringLiteral("splitFilled"))
                                                    : (across ? QStringLiteral("splitTop") : QStringLiteral("splitLeft"));
    m_chrome.value(QStringLiteral("split"))->setIcon(chromeIcon(split, ink));
    bool shown = false;
    QAction *overlays = m_actions.value(QStringLiteral("toggle_overlay"));
    overlays->setEnabled(hasHideableOverlay(m_store.selected, &shown));
    overlays->setText(overlays->isEnabled() && !shown ? tr("Show Overlays") : tr("Hide Overlays"));
}

void MainWindow::fillTintMenu(QMenu *menu, const QStringList &ids)
{
    // a colour is checked only when every target has it
    QSet<QString> colors;
    for (const QString &id : ids) {
        const Session *s = m_store.session(id);
        const Workspace *w = s ? nullptr : m_store.workspace(id);
        if (s || w)
            colors << (s ? s->tint : w->tint).color;
    }
    auto add = [&](const QString &title, const QIcon &icon, const QString &color) {
        QAction *a = menu->addAction(icon, title, this, [this, ids, color] {
            for (const QString &id : ids)
                m_store.setTint(id, color);
        });
        a->setCheckable(true);
        a->setChecked(colors == QSet<QString>{color});
    };
    auto swatch = [](const QString &color) {
        QPixmap pm(24, 24);
        pm.fill(Qt::transparent);
        QPainter p(&pm);
        p.setRenderHint(QPainter::Antialiasing);
        p.setPen(Qt::NoPen);
        p.setBrush(tintColor(color));
        p.drawEllipse(QRectF(2, 2, 20, 20));
        p.end();
        return QIcon(pm);
    };
    add(tr("None"), {}, {});
    for (const TintSwatch &c : Store::tintPalette())
        add(c.name.left(1).toUpper() + c.name.mid(1), swatch(c.name), c.name);
    // the Mac has no hex entry: a hex set over the control API shows as a checked Custom row
    if (colors.size() == 1 && colors.begin()->startsWith(QLatin1Char('#')))
        add(tr("Custom %1").arg(*colors.begin()), swatch(*colors.begin()), *colors.begin());
}

void MainWindow::sidebarMenu(const QPoint &pos)
{
    QMenu menu;
    QTreeWidgetItem *item = m_tree->itemAt(pos);
    if (item && item->data(0, SidebarRole::Kind).toInt() == SidebarRole::AssistantRow)
        return; // the Elis row is not renamed, moved or closed
    if (!item) {
        menu.addAction(QIcon::fromTheme(QStringLiteral("list-add")), tr("New Workspace…"), this, &MainWindow::newWorkspace);
        menu.exec(m_tree->viewport()->mapToGlobal(pos));
        return;
    }
    const QString id = item->data(0, SidebarRole::Id).toString();
    if (item->data(0, SidebarRole::Kind).toInt() == SidebarRole::SessionRow) {
        // right-clicking inside the selection acts on all of it; outside narrows to the row
        QStringList ids = m_tree->selectedSessionIds();
        if (!ids.contains(id))
            ids = {id};
        const Session *s = m_store.session(id);
        if (ids.size() == 1) {
            auto *clear = menu.addAction(tr("Clear Status"), this, [this, id] { m_store.setStatus(id, QStringLiteral("idle")); });
            clear->setEnabled(s->status != QLatin1String("idle"));
            menu.addSeparator();
            menu.addAction(tr("Rename"), this, [this, item] { m_tree->editItem(item); });
            menu.addAction(tr("Duplicate Session"), this, [this, id] { m_store.select(m_store.duplicateSession(id, liveCwd(id))); });
            menu.addAction(tr("New Companion"), this, [this, id] { newCompanion(id); });
            menu.addAction(tr("Duplicate as Companion"), this, [this, id] { duplicateCompanion(id); });
            if (hasPhoneGrid(id)) // fitted to a phone: the row offers the way back
                menu.addAction(QIcon::fromTheme(QStringLiteral("view-restore")), tr("Restore Terminal Size"), this, [this, id] { restoreTerminalSize(id); });
        }
        fillMoveMenu(menu.addMenu(tr("Move to")), ids);
        bool allFlagged = true;
        for (const auto &sid : ids)
            allFlagged &= m_store.session(sid)->flagged;
        menu.addAction(allFlagged ? tr("Unflag") : tr("Flag"), this, [this, ids, allFlagged] {
            for (const auto &sid : ids)
                m_store.setFlag(sid, !allFlagged);
        });
        fillTintMenu(menu.addMenu(tr("Tint")), ids);
        menu.addAction(ids.size() == 1 ? tr("Close Session") : tr("Close %1 Sessions").arg(ids.size()), this, [this, ids] { closeSessions(ids); });
    } else {
        const Workspace *w = m_store.workspace(id);
        menu.addAction(QIcon::fromTheme(QStringLiteral("tab-new")), tr("New Session"), this, [this, id] { newSession(id); });
        menu.addSeparator();
        menu.addAction(m_store.isSoleFocus(id) ? tr("Unfocus") : tr("Focus"), this, [this, id] { m_store.focusWorkspace(id, QStringLiteral("toggle")); });
        const bool member = m_store.focused.contains(id);
        menu.addAction(member ? tr("Remove from Focus") : tr("Add to Focus"), this,
                       [this, id, member] { m_store.focusWorkspace(id, member ? QStringLiteral("off") : QStringLiteral("add")); });
        menu.addSeparator();
        menu.addAction(tr("Rename"), this, [this, item] { m_tree->editItem(item); });
        bool allFlagged = !w->sessions.isEmpty();
        for (const auto &s : w->sessions)
            allFlagged &= s.flagged;
        auto *flag = menu.addAction(allFlagged ? tr("Unflag All Sessions") : tr("Flag All Sessions"), this, [this, id, allFlagged] {
            QStringList ids;
            for (const auto &s : m_store.workspace(id)->sessions)
                ids << s.id;
            for (const auto &sid : ids)
                m_store.setFlag(sid, !allFlagged);
        });
        flag->setEnabled(!w->sessions.isEmpty());
        fillTintMenu(menu.addMenu(tr("Tint")), {id});
        menu.addSeparator();
        auto *del = menu.addAction(tr("Delete Workspace"), this, [this, id] { deleteWorkspace(id); });
        del->setEnabled(m_store.workspaces.size() > 1);
    }
    menu.exec(m_tree->viewport()->mapToGlobal(pos));
}

void MainWindow::go(const QString &direction)
{
    QString error;
    if (m_store.go(direction, &error).isEmpty())
        statusBar()->showMessage(error, 2000);
}

void MainWindow::profileDialog(const char *slot)
{
    auto *part = m_panes.value(m_store.selected).main;
    if (!part || !QMetaObject::invokeMethod(part, slot, Q_ARG(QWidget *, this)))
        statusBar()->showMessage(tr("Open a session first"), 2000);
}

bool MainWindow::save()
{
    // Konsole signals directory changes only for a shown pane; /proc is authoritative for the rest
    for (auto *s : m_store.allSessions()) {
        if (const QString cwd = liveCwd(s->id); !cwd.isEmpty())
            m_store.workspaceOf(s->id)->folder = s->cwd = cwd;
        if (!m_dashboard) // the grid's sizes are transient
            recordFontSizes(s); // a Ctrl+wheel zoom in the terminal persists too
    }
    QJsonObject root = m_store.toJson();
    QJsonArray collapsed;
    for (const auto &c : std::as_const(m_store.collapsed))
        collapsed << c;
    root.insert("window", QJsonObject{{"geometry", QString::fromLatin1(saveGeometry().toBase64())},
                                      {"splitter", QString::fromLatin1(m_split->saveState().toBase64())},
                                      {"sidebar", m_sidebarAction->isChecked()},
                                      {"flaggedView", m_tree->flaggedView()},
                                      {"filePanel", !m_filePanel->isHidden() || m_dashHidFiles},
                                      {"filePanelWidth", m_filePanelWidth},
                                      {"collapsed", collapsed}});
    QSaveFile f(m_statePath);
    if (!f.open(QIODevice::WriteOnly))
        return false;
    f.write(QJsonDocument(root).toJson());
    return f.commit();
}

MainWindow::~MainWindow()
{
    // ~QWidget would delete the parts after our members are gone, while their destroyed handlers still run
    m_quitting = true;
    // a removed session's page waits for Konsole to delete its closed parts (sessionRemoved): let it before the page goes
    QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
    for (const Panes &p : std::as_const(m_panes))
        delete p.view; // its parts go with their widgets
    // a still-running PATH probe would emit finished() into our destroyed members when ~QObject kills it
    for (auto *proc : findChildren<QProcess *>()) {
        proc->disconnect(this);
        delete proc;
    }
}

void MainWindow::closeEvent(QCloseEvent *event)
{
    // closing one of several windows keeps its bundle for File > Open Window; the last one quits the app
    if (library && event->spontaneous() && !library->quitting() && library->openWindows().size() > 1 && !m_store.allSessions().isEmpty()) {
        QString name;
        for (const auto &e : library->entries())
            if (e.window == this)
                name = e.name;
        const int n = int(m_store.allSessions().size());
        if (QMessageBox::question(this, tr("Close Window"),
                                  tr("Close “%1”?").arg(name) + QStringLiteral("\n\n")
                                      + tr("This ends %n running session(s). The window can be reopened from File ▸ Open Window.", nullptr, n))
            != QMessageBox::Yes)
            return event->ignore();
    }
    m_saveTimer.stop();
    m_store.finalizePending(); // a close still inside its grace is final at quit
    if (m_store.settings.restoreMode != QLatin1String("none")) {
        captureForeground(m_store, *this); // a quit or close captures; a crash or SIGKILL cannot
    } else {
        for (Session *s : m_store.allSessions())
            s->foreground.clear(), s->splitForeground.clear();
    }
    save();
    m_quitting = true; // parts die with the window from here on; their sessions must stay saved
    QMainWindow::closeEvent(event);
    if (library)
        library->windowClosed(this, event->spontaneous());
}

KParts::ReadOnlyPart *MainWindow::partOf(QWidget *display, QString *id, bool *overlay) const
{
    QString found;
    bool over = false;
    KParts::ReadOnlyPart *part = nullptr;
    for (auto it = m_panes.cbegin(); it != m_panes.cend() && !part; ++it)
        for (KParts::ReadOnlyPart *p : {it->main, it->right})
            if (p && p->widget()->isAncestorOf(display))
                part = p, found = it.key();
    for (auto it = m_overlays.cbegin(); it != m_overlays.cend() && !part; ++it)
        if (it->part && it->part->widget()->isAncestorOf(display))
            part = it->part, found = it.key().section(QLatin1Char('|'), 0, 0), over = true;
    if (id)
        *id = found;
    if (overlay)
        *overlay = over;
    return part;
}

bool MainWindow::eventFilter(QObject *watched, QEvent *event)
{
    if (event->type() == QEvent::MouseButtonDblClick && watched->property("elisSession").isValid()) {
        const QString id = watched->property("elisSession").toString();
        if (Session *s = m_store.session(id)) {
            s->splitRatio = 0.5; // a double-click on the divider returns to an even split
            applyLayout(id);
            m_saveTimer.start();
        }
        return true;
    }
    if (event->type() == QEvent::PaletteChange && watched->inherits("Konsole::TerminalDisplay") && static_cast<QWidget *>(watched)->window() == this)
        // a scheme applied anywhere (Konsole's profile dialogs too) resets the view's opacity to the scheme's own
        KonsolePrivate::setTerminalOpacity(static_cast<QWidget *>(watched), 1 - qBound(0.0, m_store.settings.windowTransparency, 90.0) / 100);
    if (dashboardEvent(watched, event))
        return true;
    if ((event->type() == QEvent::MouseButtonPress || event->type() == QEvent::MouseButtonRelease) && watched->inherits("Konsole::TerminalDisplay")
        && static_cast<QWidget *>(watched)->window() == this) { // the app-wide filter of every window sees it: once
        auto *mouse = static_cast<QMouseEvent *>(event);
        bool ok = false;
        const bool tracking = KonsolePrivate::usesMouseTracking(static_cast<QWidget *>(watched), &ok);
        auto *display = static_cast<QWidget *>(watched);
        if (ok && mouse->button() == Qt::LeftButton && tracking && !(mouse->modifiers() & Qt::ShiftModifier)) {
            // a click the program captures is the program's, untouched; Konsole would still open a link on its Ctrl release
            if (event->type() == QEvent::MouseButtonRelease && (mouse->modifiers() & Qt::ControlModifier)) {
                int type = 0;
                KonsolePrivate::linkAt(display, mouse->position().toPoint(), false, &type);
                if (QObject *ks = type ? sessionOf(partOf(display)) : nullptr)
                    KonsolePrivate::holdLinks(ks);
            }
        }
#ifdef ELIS_HAS_WEBENGINE
        else if (ok && mouse->button() == Qt::LeftButton) {
            mouse->setModifiers(linkClick(display, mouse, mouse->modifiers(), tracking));
        }
#endif
    }
    if (event->type() == QEvent::FocusIn && watched->isWidgetType())
        for (auto it = m_panes.begin(); it != m_panes.end(); ++it)
            if (it->right && it->main) {
                if (it->right->widget()->isAncestorOf(static_cast<QWidget *>(watched)))
                    m_splitFocused.insert(it.key(), true);
                else if (it->main->widget()->isAncestorOf(static_cast<QWidget *>(watched)))
                    m_splitFocused.insert(it.key(), false);
            }
    if (event->type() == QEvent::Resize && watched->property("elisOverlayHost").isValid())
        layoutOverlays(watched->property("elisOverlayHost").toString());
    if ((event->type() == QEvent::KeyPress || event->type() == QEvent::MouseButtonPress || event->type() == QEvent::Wheel) && watched->isWidgetType()
        && static_cast<QWidget *>(watched)->window() == this)
        m_idle.restart(); // auto-follow waits for input idleness in this window
    if (event->type() == QEvent::KeyPress && !m_quitting) {
        auto *w = qobject_cast<QWidget *>(watched);
        auto *key = static_cast<QKeyEvent *>(event);
        if (w && m_stack->isAncestorOf(w) && !m_assistantView->isAncestorOf(w) && !isOwnShortcut(key) && !key->isAutoRepeat()) {
            const bool interrupt = key->key() == Qt::Key_Escape || (key->key() == Qt::Key_C && key->modifiers() == Qt::ControlModifier);
            const bool submit = (key->key() == Qt::Key_Return || key->key() == Qt::Key_Enter) && !(key->modifiers() & ~Qt::KeypadModifier);
            m_store.keyPressed(m_store.selected, interrupt ? Store::Key::Interrupt : submit ? Store::Key::Submit : Store::Key::Plain);
        }
    }
    return QMainWindow::eventFilter(watched, event);
}
