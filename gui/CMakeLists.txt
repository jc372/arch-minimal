cmake_minimum_required(VERSION 3.20)
project(ArchMinimalInstaller VERSION 0.1.0 LANGUAGES CXX)
include(GNUInstallDirs)
set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
find_package(Qt6 6.8 REQUIRED COMPONENTS Gui Qml Quick QuickControls2)
qt_standard_project_setup(REQUIRES 6.8)

qt_add_executable(arch-minimal-installer-gui src/main.cpp src/backend.cpp)
qt_add_qml_module(arch-minimal-installer-gui URI Installer VERSION 1.0 QML_FILES
  qml/Main.qml qml/Step.qml qml/WelcomePage.qml qml/NetworkPage.qml qml/DiskPage.qml qml/DiskBar.qml
  qml/AboutYouPage.qml qml/SummaryPage.qml qml/InstallPage.qml qml/Field.qml qml/Btn.qml qml/IdleScreen.qml)
# When it was built, shown in the window: which build a screen comes from is then never a guess.
string(TIMESTAMP INSTALLER_BUILT "%Y-%m-%d %H:%M")
target_compile_definitions(arch-minimal-installer-gui PRIVATE INSTALLER_BUILT="${INSTALLER_BUILT}")
target_link_libraries(arch-minimal-installer-gui PRIVATE Qt6::Gui Qt6::Qml Qt6::Quick Qt6::QuickControls2)

install(TARGETS arch-minimal-installer-gui RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(PROGRAMS arch-minimal-installer DESTINATION ${CMAKE_INSTALL_BINDIR})
