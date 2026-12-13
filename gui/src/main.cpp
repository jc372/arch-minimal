#include "backend.h"
#include <QDir>
#include <QFileInfo>
#include <QFontDatabase>
#include <QGuiApplication>
#include <QQmlApplicationEngine>
#include <QQmlContext>
#include <QQuickStyle>
#include <QQuickWindow>
#include <QTimer>
#include <cstdio>
#include <functional>
#include <memory>

// Every key press, click and pointer movement counts as activity, for the idle screen (an OLED must not show the same
// picture for long).
class ActivityFilter : public QObject {
public:
    explicit ActivityFilter(Backend *backend) : m_backend(backend) {}
    bool eventFilter(QObject *watched, QEvent *event) override {
        switch (event->type()) {
        case QEvent::KeyPress: case QEvent::MouseMove: case QEvent::MouseButtonPress: case QEvent::Wheel:
        case QEvent::TouchBegin: case QEvent::HoverMove:
            m_backend->activity();
            break;
        default: break;
        }
        return QObject::eventFilter(watched, event);
    }
private:
    Backend *m_backend;
};

int main(int argc, char *argv[]) {
    QGuiApplication app(argc, argv);
    QQuickStyle::setStyle("Material");
    app.setApplicationName("arch-minimal-installer");
    app.setApplicationDisplayName("Install Arch Linux");
    app.setApplicationVersion(QStringLiteral(INSTALLER_BUILT));
    if (QFontDatabase::families().contains("Inter")) app.setFont(QFont("Inter", app.font().pointSize()));

    // The installer script: INSTALLER_SCRIPT, or the copy of this repo on the live system.
    const QString script = qEnvironmentVariable("INSTALLER_SCRIPT", "/root/arch-minimal/install.sh");
    Backend backend(script);
    ActivityFilter filter(&backend);
    app.installEventFilter(&filter);

    QQmlApplicationEngine engine;
    engine.rootContext()->setContextProperty("backend", &backend);
    engine.loadFromModule("Installer", "Main");
    if (engine.rootObjects().isEmpty()) return 1;
    auto *window = qobject_cast<QQuickWindow *>(engine.rootObjects().first());

    // For development: INSTALLER_SCREENSHOTS=folder saves each page as a picture, then quits. INSTALLER_DEMO=1 fills
    // in example answers so every page has something to show.
    const QString shots = qEnvironmentVariable("INSTALLER_SCREENSHOTS");
    if (!shots.isEmpty()) {
        QDir().mkpath(shots);
        // Each page, then the confirmation over the summary, then the install running.
        struct Shot { QString name; std::function<void()> before; };
        auto shotList = std::make_shared<QList<Shot>>();
        for (int i = 0; i < window->property("pageCount").toInt() - 1; ++i)
            *shotList << Shot{QString::number(i), [window, i] { window->setProperty("page", i); }};
        *shotList << Shot{"zones", [window] {
            window->setProperty("page", 3);
            if (auto *zone = window->findChild<QObject *>("zone"))
                if (auto *popup = zone->property("popup").value<QObject *>()) QMetaObject::invokeMethod(popup, "open");
        }};
        *shotList << Shot{"summary", [window] {
            if (auto *zone = window->findChild<QObject *>("zone"))
                if (auto *popup = zone->property("popup").value<QObject *>()) QMetaObject::invokeMethod(popup, "close");
            window->setProperty("page", 4);
        }};
        *shotList << Shot{"confirm", [window] { QMetaObject::invokeMethod(window, "next"); }}
                  << Shot{"install", [window] { QMetaObject::invokeMethod(window, "start"); }};
        auto *timer = new QTimer(window);
        auto at = std::make_shared<int>(-1);
        QObject::connect(timer, &QTimer::timeout, window, [window, shots, shotList, at, timer] {
            if (*at >= 0) {
                const QString file = QString("%1/%2-%3.png").arg(shots, (*shotList)[*at].name, window->property("pageName").toString());
                std::fprintf(stderr, "screenshot %s: %s\n", qPrintable(file), window->grabWindow().save(file) ? "saved" : "failed");
            }
            if (++*at >= shotList->size()) { timer->stop(); QCoreApplication::quit(); return; }
            (*shotList)[*at].before();
        });
        if (qEnvironmentVariableIsSet("INSTALLER_DEMO_DIR")) {
            window->setProperty("user", "alex");
            window->setProperty("hostname", "zenbook");
            window->setProperty("timezone", "America/Chicago");
            // INSTALLER_DEMO_CHOICE=disk:way picks them, with the confirmation typed, as a person would.
            // The way may itself hold a colon (pick:nvme0n1p17+nvme0n1p18): the disk is what comes before the first.
            const QString choice = qEnvironmentVariable("INSTALLER_DEMO_CHOICE");
            if (const qsizetype at = choice.indexOf(':'); at > 0) {
                window->setProperty("disk", choice.left(at));
                window->setProperty("mode", choice.mid(at + 1));
                window->setProperty("deleteText", "DELETE");
                window->setProperty("eraseName", choice.left(at));
            }
        }
        timer->start(2500);
    }
    backend.checkNetwork();
    backend.scanWifi();
    backend.loadDisks();
    return app.exec();
}
