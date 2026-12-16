#pragma once
#include <QDateTime>
#include <QObject>
#include <QProcess>
#include <QStringList>
#include <QTimer>
#include <QVariant>

// Everything the window does on the computer. The install itself is install.sh, run as it is: the window gives it
// the answers (ANSWER_* variables) and the two secrets through a pipe, and shows what it prints.
class Backend : public QObject {
    Q_OBJECT
    Q_PROPERTY(QString online READ online NOTIFY onlineChanged)               // "checking", "yes", "no"
    Q_PROPERTY(QVariantList wifi READ wifi NOTIFY wifiChanged)
    Q_PROPERTY(QString wifiStatus READ wifiStatus NOTIFY wifiChanged)
    Q_PROPERTY(QString wifiLink READ wifiLink NOTIFY wifiChanged)
    Q_PROPERTY(QString wifiErrors READ wifiErrors NOTIFY wifiChanged)        // the last failed connect's messages and log            // the access point in use: band, signal, speed
    Q_PROPERTY(QString onlineDetail READ onlineDetail NOTIFY onlineChanged)  // why the last check failed
    Q_PROPERTY(QVariantList disks READ disks NOTIFY disksChanged)
    Q_PROPERTY(bool disksLoading READ disksLoading NOTIFY disksChanged)
    Q_PROPERTY(QStringList timezones READ timezones CONSTANT)
    Q_PROPERTY(QString timezone READ timezone CONSTANT)
    Q_PROPERTY(QString machine READ machine CONSTANT)
    Q_PROPERTY(bool dryRun READ dryRun CONSTANT)
    Q_PROPERTY(QString state READ state NOTIFY stateChanged)                  // "idle", "running", "done", "failed"
    Q_PROPERTY(QString step READ step NOTIFY progressChanged)
    Q_PROPERTY(int stepNumber READ stepNumber NOTIFY progressChanged)
    Q_PROPERTY(double progress READ progress NOTIFY progressChanged)
    Q_PROPERTY(QString detail READ detail NOTIFY progressChanged)
    Q_PROPERTY(QString count READ count NOTIFY progressChanged)
    Q_PROPERTY(QString failure READ failure NOTIFY stateChanged)
    Q_PROPERTY(QString log READ log NOTIFY logChanged)
    Q_PROPERTY(bool idle READ idle NOTIFY idleChanged)

public:
    explicit Backend(QString script, QObject *parent = nullptr);
    QString online() const { return m_online; }
    QVariantList wifi() const { return m_wifi; }
    QString wifiStatus() const { return m_wifiStatus; }
    QString wifiLink() const { return m_wifiLink; }
    QString wifiErrors() const { return m_wifiErrors; }
    QString onlineDetail() const { return m_onlineDetail; }
    QVariantList disks() const { return m_disks; }
    bool disksLoading() const { return m_disksLoading; }
    QStringList timezones() const;
    QString timezone() const;
    QString machine() const;
    bool dryRun() const { return qEnvironmentVariable("DRY_RUN") == "1"; }
    QString state() const { return m_state; }
    QString step() const { return m_step; }
    int stepNumber() const { return m_stepNumber; }
    double progress() const { return m_progress; }
    QString count() const { return m_count; }
    QString detail() const { return m_detail; }
    QString failure() const { return m_failure; }
    QString log() const { return m_log; }
    bool idle() const { return m_idle; }

    Q_INVOKABLE void checkNetwork();
    Q_INVOKABLE void scanWifi(bool rescan = true);
    Q_INVOKABLE void connectWifi(const QString &ssid, const QString &password);
    Q_INVOKABLE void loadDisks();
    Q_INVOKABLE void install(const QVariantMap &answers, const QString &passphrase, const QString &password);
    Q_INVOKABLE void reset();
    Q_INVOKABLE void reboot();
    Q_INVOKABLE void powerOff();
    Q_INVOKABLE void textInstaller();
    void activity();                       // any key, click or pointer movement

signals:
    void onlineChanged();
    void wifiChanged();
    void disksChanged();
    void stateChanged();
    void progressChanged();
    void logChanged();
    void idleChanged();

private:
    void showWifiLog(const QString &nmcli, const QDateTime &since);
    static QString describe(const QString &line);
    void readOutput();
    void handleLine(const QString &line);
    void finished(int code);

    QString m_script;
    QString m_online = "checking";
    QVariantList m_wifi;
    QString m_wifiStatus;
    QString m_wifiLink;
    QString m_wifiErrors;
    QString m_onlineDetail;
    bool m_scanning = false;
    QVariantList m_disks;
    bool m_disksLoading = false;
    QString m_state = "idle";
    QString m_step;
    int m_stepNumber = 0;
    double m_progress = 0;
    QString m_count;   // the package step's own count: "123 of 1204 packages installed"
    QString m_detail;
    QString m_failure;
    QString m_log;
    QByteArray m_pending;
    QProcess *m_install = nullptr;
    QTimer m_idleTimer;
    bool m_idle = false;
};
