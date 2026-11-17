// SPDX-FileCopyrightText: 2026 Crown Orange, Bulgaria
//
// SPDX-License-Identifier: Apache-2.0

// Loads a QML scene in a window of the offscreen platform, renders it with the
// software scene graph and prints one key=value line per fact the smoke check
// asserts: the Qt version it was built with and the one it runs against, the
// scene's content and rendering, and that each installed Qt module is linked
// and does its work: Svg, the image formats, WebSockets and the shader baker.

#include <QtCore/QByteArray>
#include <QtCore/QCoreApplication>
#include <QtCore/QFile>
#include <QtCore/QUrl>
#include <QtCore/QVariant>
#include <QtGui/QGuiApplication>
#include <QtGui/QImage>
#include <QtGui/QImageReader>
#include <QtQuick/QQuickItem>
#include <QtQuick/QQuickView>
#include <QtQuick/QQuickWindow>
#include <QtSvg/QSvgRenderer>
#include <QtWebSockets/QWebSocket>
#include <cstdio>

int main(int argc, char * argv[])
{
    QQuickWindow::setGraphicsApi(QSGRendererInterface::Software);
    QGuiApplication app(argc, argv);

    QQuickView view;
    view.setSource(QUrl(QStringLiteral("qrc:/qt/qml/DevenvSmoke/Main.qml")));
    if (view.status() != QQuickView::Ready)
    {
        std::fprintf(stderr, "the scene does not load\n");
        return 1;
    }
    view.show();
    QImage const frame = view.grabWindow();

    std::printf("qt=%s\n", QT_VERSION_STR);
    std::printf("runtime=%s\n", qVersion());
    std::printf("scene=%s\n", qPrintable(view.rootObject()->property("greeting").toString()));
    std::printf("pixel=%s\n", qPrintable(frame.pixelColor(32, 24).name()));

    QSvgRenderer const svg(QByteArrayLiteral(
        "<svg xmlns='http://www.w3.org/2000/svg' width='4' height='4'><rect width='4' height='4'/></svg>"));
    std::printf("svg=%s\n", svg.isValid() ? "ok" : "invalid");

    std::printf("webp=%s\n", QImageReader::supportedImageFormats().contains("webp") ? "ok" : "missing");

    QWebSocket const socket;
    std::printf("websockets=%s\n", socket.state() == QAbstractSocket::UnconnectedState ? "ok" : "unexpected");

    QFile shader(QStringLiteral(":/fill.frag.qsb"));
    std::printf("shadertools=%s\n", shader.open(QIODevice::ReadOnly) && shader.size() > 0 ? "ok" : "missing");
    return 0;
}
