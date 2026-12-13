#include "backend.h"
#include <QCoreApplication>
#include <QFile>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QRegularExpression>
#include <QTimeZone>
#include <fcntl.h>
#include <unistd.h>

namespace {
QString readFile(const QString &path) {
    QFile f(path);
    return f.open(QIODevice::ReadOnly) ? QString::fromUtf8(f.readAll()).trimmed() : QString();
}

// nmcli -t separates fields with ':' and writes a ':' inside a field as '\:'.
QStringList splitTerse(const QString &line) {
    QStringList fields{QString()};
    for (int i = 0; i < line.size(); ++i) {
        if (line[i] == '\\' && i + 1 < line.size()) fields.last() += line[++i];
        else if (line[i] == ':') fields << QString();
        else fields.last() += line[i];
    }
    return fields;
}

// The install's share of the bar at the start of each numbered step: downloading and installing the packages (9)
// takes most of the time.
constexpr double kStepStart[] = {0, 0, 0.01, 0.02, 0.04, 0.05, 0.06, 0.08, 0.10, 0.12, 0.85, 0.93, 1.0};
}

Backend::Backend(QString script, QObject *parent) : QObject(parent), m_script(std::move(script)) {
    const int seconds = qEnvironmentVariableIsSet("INSTALLER_IDLE_SECONDS")
        ? qEnvironmentVariableIntValue("INSTALLER_IDLE_SECONDS") : 300;
    m_idleTimer.setInterval(seconds * 1000);
    m_idleTimer.setSingleShot(true);
    connect(&m_idleTimer, &QTimer::timeout, this, [this] { m_idle = true; emit idleChanged(); });
    m_idleTimer.start();
}

void Backend::activity() {
    m_idleTimer.start();
    if (m_idle) { m_idle = false; emit idleChanged(); }
}

QString Backend::machine() const {
    const QString name = readFile("/sys/class/dmi/id/sys_vendor") + " " + readFile("/sys/class/dmi/id/product_name");
    return name.trimmed();
}

QStringList Backend::timezones() const {
    QStringList zones{"UTC"};
    for (const QByteArray &id : QTimeZone::availableTimeZoneIds()) {
        const QString zone = QString::fromUtf8(id);
        // Regions only (Europe/Paris), not the old aliases (EST5EDT, Etc/GMT+3).
        if (zone.contains('/') && !zone.startsWith("Etc/") && !zone.startsWith("SystemV/")) zones << zone;
    }
    zones.removeDuplicates();
    return zones;
}

QString Backend::timezone() const {
    const QString zone = QString::fromUtf8(QTimeZone::systemTimeZoneId());
    return zone.isEmpty() ? "UTC" : zone;
}

void Backend::checkNetwork() {
    m_online = "checking";
    emit onlineChanged();
    auto *p = new QProcess(this);
    connect(p, &QProcess::finished, this, [this, p](int code) {
        m_online = code == 0 ? "yes" : "no";
        emit onlineChanged();
        p->deleteLater();
    });
    // The same check install.sh makes: the package server answers.
    p->start("curl", {"-fsS", "-o", "/dev/null", "--max-time", "8", "https://pkgs.omarchy.org/"});
}

void Backend::scanWifi() {
    m_wifiStatus = "Looking for Wi-Fi networks…";
    emit wifiChanged();
    auto *p = new QProcess(this);
    connect(p, &QProcess::finished, this, [this, p](int code) {
        QVariantList list;
        QStringList seen;
        for (const QString &line : QString::fromUtf8(p->readAllStandardOutput()).split('\n', Qt::SkipEmptyParts)) {
            const QStringList f = splitTerse(line);
            if (f.size() < 4 || f[0].isEmpty() || seen.contains(f[0])) continue;
            seen << f[0];
            list << QVariantMap{{"ssid", f[0]}, {"signal", f[1].toInt()}, {"security", f[2]}, {"active", f[3] == "*"}};
        }
        m_wifi = list;
        m_wifiStatus = code != 0 ? "No Wi-Fi adapter found. Plug in a network cable, or use a USB Wi-Fi adapter."
            : list.isEmpty() ? "No Wi-Fi networks found." : QString();
        emit wifiChanged();
        p->deleteLater();
    });
    p->start("nmcli", {"-t", "-f", "SSID,SIGNAL,SECURITY,IN-USE", "device", "wifi", "list", "--rescan", "yes"});
}

void Backend::connectWifi(const QString &ssid, const QString &password) {
    m_wifiStatus = "Connecting to " + ssid + "…";
    emit wifiChanged();
    auto *p = new QProcess(this);
    p->setProcessChannelMode(QProcess::MergedChannels);
    connect(p, &QProcess::finished, this, [this, p, ssid](int code) {
        const QString out = QString::fromUtf8(p->readAll()).trimmed();
        m_wifiStatus = code == 0 ? "Connected to " + ssid + "."
                                 : "Couldn't connect to " + ssid + ". " + out.section('\n', -1);
        emit wifiChanged();
        p->deleteLater();
        checkNetwork();
        scanWifi();
    });
    if (password.isEmpty()) {
        p->start("nmcli", {"--wait", "30", "device", "wifi", "connect", ssid});
        return;
    }
    // The password goes to NetworkManager through a pipe (passwd-file /dev/stdin), not on a command line.
    const QString script = R"(nmcli connection delete id "$1" >/dev/null 2>&1
nmcli connection add type wifi con-name "$1" ifname '*' ssid "$1" wifi-sec.key-mgmt "$2" >/dev/null || exit
{ printf '802-11-wireless-security.psk:'; cat; } | nmcli --wait 30 connection up id "$1" passwd-file /dev/stdin)";
    const bool sae = [&] {
        for (const QVariant &v : m_wifi) {
            const QVariantMap n = v.toMap();
            if (n["ssid"] == ssid) return n["security"].toString().contains("WPA3") && !n["security"].toString().contains("WPA2");
        }
        return false;
    }();
    p->start("bash", {"-c", script, "connect-wifi", ssid, sae ? "sae" : "wpa-psk"});
    p->write(password.toUtf8() + "\n");
    p->closeWriteChannel();
}

void Backend::loadDisks() {
    m_disksLoading = true;
    emit disksChanged();
    auto *p = new QProcess(this);
    connect(p, &QProcess::finished, this, [this, p] {
        QVariantList list;
        for (const QString &line : QString::fromUtf8(p->readAllStandardOutput()).split('\n', Qt::SkipEmptyParts)) {
            const QStringList f = line.split('\t');
            if (f.size() < 6) continue;
            const QString name = f[0];
            const qint64 sector = qMax(512LL, readFile("/sys/block/" + name + "/queue/logical_block_size").toLongLong());
            qint64 bytes = readFile("/sys/block/" + name + "/size").toLongLong() * 512;
            if (bytes == 0) bytes = qint64(f[1].chopped(1).toDouble() * (f[1].endsWith('T') ? 1LL << 40 : 1LL << 30));
            // The partitions, for the picture of the disk: from sfdisk's read-only JSON dump.
            QVariantList parts;
            QByteArray json;
            if (qEnvironmentVariableIsSet("INSTALLER_DEMO_DIR")) {   // for screenshots: made-up disks
                QFile f(qEnvironmentVariable("INSTALLER_DEMO_DIR") + "/" + name + ".json");
                if (f.open(QIODevice::ReadOnly)) json = f.readAll();
            } else {
                QProcess dump;
                dump.start("sfdisk", {"--json", "/dev/" + name});
                dump.waitForFinished(5000);
                json = dump.readAllStandardOutput();
            }
            const QJsonObject table = QJsonDocument::fromJson(json).object()["partitiontable"].toObject();
            for (const QJsonValue &v : table["partitions"].toArray()) {
                const QJsonObject o = v.toObject();
                parts << QVariantMap{{"node", o["node"].toString()}, {"start", double(o["start"].toInteger() * sector)},
                                     {"size", double(o["size"].toInteger() * sector)}, {"name", o["name"].toString()},
                                     {"type", o["type"].toString()}};
            }
            // What can be done with it (install.sh's scan_disks): free, blank, pick, erase.
            const QStringList ways = f.value(6) == "-" ? QStringList() : f.value(6).split(',', Qt::SkipEmptyParts);
            // Every partition, in the order they lie on the disk, and whether an install may take its place:
            // "node|lo|hi|size|fstype|partlabel|label|kind|status|os name|partner|booted|detail", ";"-separated. lo
            // and hi in sectors; size as lsblk gives it (450M, 48G). partner: the other half of an install (an EFI
            // partition and the root it starts), picked together or not at all. booted: the firmware boot entries
            // that start it, a working install. detail: what identifies it, in words.
            QVariantList pickList;
            if (f.value(10) != "-")
                for (const QString &entry : f.value(10).split(';', Qt::SkipEmptyParts)) {
                    const QStringList e = entry.split('|');
                    const auto field = [&e](int i) { return e.value(i) == "-" ? QString() : e.value(i); };
                    pickList << QVariantMap{{"node", e.value(0)}, {"lo", double(e.value(1).toLongLong() * sector)},
                        {"hi", double(e.value(2).toLongLong() * sector)}, {"size", e.value(3)},
                        {"fs", field(4)}, {"partlabel", field(5)}, {"label", field(6)}, {"kind", e.value(7)},
                        {"status", e.value(8)}, {"os", field(9)}, {"partner", field(10)}, {"booted", field(11)},
                        {"detail", field(12)}};
                }
            list << QVariantMap{{"name", name}, {"size", f[1]}, {"model", f[2] == "-" ? QString() : f[2]},
                                {"verdict", f[3]}, {"freeGib", f[4].toInt()}, {"note", f[5]},
                                {"ways", ways}, {"eraseGib", f.value(7).toInt()},
                                {"eraseNote", f.value(8) == "-" ? QString() : f.value(8)},
                                {"windows", f.value(9) == "-" ? QString() : f.value(9)}, {"pickList", pickList},
                                {"bytes", double(bytes)}, {"partitions", parts}};
        }
        m_disks = list;
        m_disksLoading = false;
        emit disksChanged();
        p->deleteLater();
    });
    p->start("bash", {m_script, "--list-disks"});
}

void Backend::install(const QVariantMap &answers, const QString &passphrase, const QString &password) {
    if (m_install) return;
    m_log.clear();
    m_failure.clear();
    m_step = "Starting";
    m_stepNumber = 0;
    m_progress = 0;
    m_count.clear();
    m_detail.clear();
    m_state = "running";
    emit stateChanged();
    emit progressChanged();
    emit logChanged();

    // The secrets, one per line, through a pipe the script reads as file descriptor 3 (SECRETS_FD). They fit in the
    // pipe's buffer, so they're written before the script starts.
    int fds[2];
    if (pipe2(fds, O_CLOEXEC) != 0) {
        m_failure = "Couldn't make a pipe for the passwords.";
        m_state = "failed";
        emit stateChanged();
        return;
    }
    const QByteArray secrets = passphrase.toUtf8() + "\n" + password.toUtf8() + "\n";
    const bool written = ::write(fds[1], secrets.constData(), secrets.size()) == secrets.size();
    ::close(fds[1]);
    if (!written) { ::close(fds[0]); return; }

    m_install = new QProcess(this);
    QProcessEnvironment env = QProcessEnvironment::systemEnvironment();
    env.insert("ARCHMIN_GUI", "1");
    env.insert("SECRETS_FD", "3");
    env.insert("TERM", "dumb");
    for (auto it = answers.begin(); it != answers.end(); ++it) env.insert("ANSWER_" + it.key(), it.value().toString());
    env.insert("ANSWER_CONFIRM", "INSTALL");
    m_install->setProcessEnvironment(env);
    m_install->setProcessChannelMode(QProcess::MergedChannels);
    const int readEnd = fds[0];
    m_install->setChildProcessModifier([readEnd] { ::dup2(readEnd, 3); });
    connect(m_install, &QProcess::readyRead, this, &Backend::readOutput);
    connect(m_install, &QProcess::finished, this, [this, readEnd](int code, QProcess::ExitStatus status) {
        Q_UNUSED(readEnd);
        finished(status == QProcess::NormalExit ? code : 1);
    });
    m_install->start("bash", {m_script});
    ::close(readEnd);
    // Nothing is typed into it: anything that would wait for the keyboard gets end-of-file and stops instead.
    m_install->closeWriteChannel();
}

void Backend::readOutput() {
    m_pending += m_install->readAll();
    // pacman redraws its progress lines with carriage returns: each one counts as a line.
    static const QRegularExpression ansi("\x1b\\[[0-9;?]*[A-Za-z]|\x1b\\][^\x07\x1b]*(\x07|\x1b\\\\)");
    int at;
    while ((at = m_pending.indexOf('\n')) >= 0 || (at = m_pending.indexOf('\r')) >= 0) {
        QString line = QString::fromUtf8(m_pending.left(at));
        m_pending.remove(0, at + 1);
        line.remove(ansi);
        handleLine(line);
    }
}

void Backend::handleLine(const QString &line) {
    static const QRegularExpression heading("^━━ (?:(\\d+)\\. )?(.*)$");
    static const QRegularExpression packages("Packages \\((\\d+)\\)");
    static int total = 0, downloaded = 0;
    if (line.trimmed().isEmpty()) return;
    m_log += line + "\n";
    if (m_log.size() > 400000) m_log = m_log.right(300000);
    emit logChanged();

    if (const auto m = heading.match(line); m.hasMatch()) {
        if (!m.captured(1).isEmpty()) m_stepNumber = m.captured(1).toInt();
        m_step = m.captured(2);
        if (m_step == "Done") m_stepNumber = 12;
        m_progress = kStepStart[qBound(0, m_stepNumber, 12)];
        m_detail.clear();
        m_count.clear();
        emit progressChanged();
        return;
    }
    // Step 9: counts, not a percentage. pacstrap prints how many packages; then a line for each one downloaded and,
    // without a terminal, "installing <name>..." for each one installed. Shown only while there's a total to count to.
    if (m_stepNumber == 9) {
        static const QRegularExpression installing("^(\\(\\s*\\d+/\\d+\\) )?(installing|upgrading|reinstalling) \\S+");
        static int installed = 0;
        if (const auto m = packages.match(line); m.hasMatch()) { total = m.captured(1).toInt(); downloaded = 0; installed = 0; }
        else if (total && line.contains(" downloading...")) downloaded = qMin(total, downloaded + 1);
        else if (total && installing.match(line.trimmed()).hasMatch()) installed = qMin(total, installed + 1);
        if (total)
            m_count = installed ? QString("%1 of %2 packages installed").arg(installed).arg(total)
                                : QString("%1 of %2 packages downloaded").arg(downloaded).arg(total);
    }
    m_detail = line.trimmed().left(140);
    emit progressChanged();
}

void Backend::finished(int code) {
    m_install->deleteLater();
    m_install = nullptr;
    if (code == 0) {
        m_progress = 1;
        m_state = "done";
    } else {
        m_state = "failed";
        // install.sh's own message, when it stopped on purpose ("install.sh: ...").
        const QStringList lines = m_log.split('\n', Qt::SkipEmptyParts);
        for (auto it = lines.rbegin(); it != lines.rend(); ++it)
            if (it->startsWith("install.sh: ")) { m_failure = it->mid(12); break; }
        // Otherwise the command's own error, such as pacman's "error: failed retrieving file ... Operation too slow":
        // the first error line of the last group of them, which is usually the cause.
        if (m_failure.isEmpty()) {
            QString first;
            for (auto it = lines.rbegin(); it != lines.rend(); ++it) {
                const QString l = it->trimmed();
                if (l.startsWith("error:", Qt::CaseInsensitive) || l.startsWith("ERROR:")) first = l;
                else if (!first.isEmpty() && !l.startsWith("warning:")) break;
            }
            m_failure = !first.isEmpty() ? first
                : "A command failed (exit status " + QString::number(code) + "). The log below shows which.";
        }
    }
    emit progressChanged();
    emit stateChanged();
}

void Backend::reset() {
    if (m_install) return;
    m_state = "idle";
    m_failure.clear();
    m_stepNumber = 0;
    m_progress = 0;
    m_count.clear();
    emit stateChanged();
    emit progressChanged();
}

void Backend::reboot() { QProcess::startDetached("systemctl", {"reboot"}); }
void Backend::powerOff() { QProcess::startDetached("systemctl", {"poweroff"}); }
void Backend::textInstaller() { QCoreApplication::exit(3); }
