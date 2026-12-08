import QtQuick
import QtQuick.Shapes
import qs.Commons
import qs.Commons as Commons

// Vector cloud icon with knocked-out arrow / upload percentage (%) inside the
// cloud belly so progress remains crisp and legible even in compact bar slots.
Item {
  id: root

  property real iconSize: Style.font.icon
  readonly property real aspectRatio: 1.42
  property color color: Commons.Color.foreground
  property color innerColor: Commons.Color.background
  property string stateMode: "idle" // idle | hashing | uploading | finalizing | verifying | cleaning | paused | error
  property int percent: 0
  property string fontFamily: Style.font.family

  width: Math.round(iconSize * aspectRatio)
  height: Math.round(iconSize)
  implicitWidth: width
  implicitHeight: height

  readonly property bool activeMode: stateMode === "hashing" || stateMode === "uploading" || stateMode === "finalizing" || stateMode === "verifying" || stateMode === "cleaning"
  readonly property bool isError: stateMode === "error"
  readonly property bool isPaused: stateMode === "paused"
  readonly property bool isIdle: !activeMode && !isError && !isPaused
  readonly property int clampedPct: Math.max(0, Math.min(100, Math.round(percent)))
  readonly property bool compactSize: height < 26
  readonly property string centerLabel: {
    if (stateMode === "hashing") return "…"
    if (stateMode === "error") return "!"
    if (stateMode === "finalizing" || stateMode === "verifying" || stateMode === "cleaning") return compactSize ? "99" : "99%"
    if (stateMode === "uploading") {
      if (compactSize) return String(clampedPct)
      return String(clampedPct) + "%"
    }
    return ""
  }

  Shape {
    id: cloudShape
    anchors.fill: parent
    antialiasing: true
    layer.enabled: true
    layer.samples: 4

    readonly property real w: root.width
    readonly property real h: root.height

    // Solid cloud silhouette for maximum interior space and contrast.
    ShapePath {
      strokeColor: "transparent"
      strokeWidth: 0
      fillColor: root.color
      capStyle: ShapePath.RoundCap
      joinStyle: ShapePath.RoundJoin

      startX: cloudShape.w * 0.22
      startY: cloudShape.h * 0.90

      PathCubic {
        control1X: cloudShape.w * 0.05; control1Y: cloudShape.h * 0.90
        control2X: cloudShape.w * 0.02; control2Y: cloudShape.h * 0.56
        x: cloudShape.w * 0.18;         y: cloudShape.h * 0.45
      }
      PathCubic {
        control1X: cloudShape.w * 0.18; control1Y: cloudShape.h * 0.14
        control2X: cloudShape.w * 0.50; control2Y: cloudShape.h * 0.06
        x: cloudShape.w * 0.65;         y: cloudShape.h * 0.25
      }
      PathCubic {
        control1X: cloudShape.w * 0.78; control1Y: cloudShape.h * 0.22
        control2X: cloudShape.w * 0.88; control2Y: cloudShape.h * 0.35
        x: cloudShape.w * 0.85;         y: cloudShape.h * 0.47
      }
      PathCubic {
        control1X: cloudShape.w * 0.98; control1Y: cloudShape.h * 0.52
        control2X: cloudShape.w * 0.96; control2Y: cloudShape.h * 0.90
        x: cloudShape.w * 0.78;         y: cloudShape.h * 0.90
      }
      PathLine {
        x: cloudShape.w * 0.22
        y: cloudShape.h * 0.90
      }
    }

    // Idle state: knocked-out upward upload arrow inside the cloud.
    ShapePath {
      strokeColor: root.isIdle ? root.innerColor : "transparent"
      strokeWidth: root.isIdle ? Math.max(1.5, Math.min(3.2, cloudShape.h * 0.125)) : 0
      fillColor: "transparent"
      capStyle: ShapePath.RoundCap
      joinStyle: ShapePath.RoundJoin

      startX: cloudShape.w * 0.50
      startY: cloudShape.h * 0.76
      PathLine { x: cloudShape.w * 0.50; y: cloudShape.h * 0.39 }
      PathMove { x: cloudShape.w * 0.37; y: cloudShape.h * 0.51 }
      PathLine { x: cloudShape.w * 0.50; y: cloudShape.h * 0.38 }
      PathLine { x: cloudShape.w * 0.63; y: cloudShape.h * 0.51 }
    }
  }

  // Paused state: crisp dual bars inside the cloud belly.
  Row {
    visible: root.isPaused
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.verticalCenter: parent.verticalCenter
    anchors.verticalCenterOffset: Math.round(root.height * 0.10)
    spacing: Math.max(2, Math.round(root.height * 0.12))

    Rectangle {
      width: Math.max(2, Math.round(root.height * 0.13))
      height: Math.max(5, Math.round(root.height * 0.36))
      radius: 0.75
      color: root.innerColor
    }
    Rectangle {
      width: Math.max(2, Math.round(root.height * 0.13))
      height: Math.max(5, Math.round(root.height * 0.36))
      radius: 0.75
      color: root.innerColor
    }
  }

  // Active / hashing / error text centered inside the cloud belly.
  Text {
    visible: root.centerLabel !== ""
    textFormat: Text.PlainText
    anchors.horizontalCenter: parent.horizontalCenter
    anchors.verticalCenter: parent.verticalCenter
    anchors.verticalCenterOffset: Math.round(root.height * 0.10)
    text: root.centerLabel
    color: root.innerColor
    font.family: root.fontFamily
    font.bold: true
    font.pixelSize: {
      var len = root.centerLabel.length
      if (len >= 3) return Math.max(7, Math.round(root.height * 0.44))
      if (len === 2) return Math.max(8, Math.round(root.height * 0.55))
      return Math.max(9, Math.round(root.height * 0.60))
    }
    renderType: Text.NativeRendering
    horizontalAlignment: Text.AlignHCenter
    verticalAlignment: Text.AlignVCenter
  }
}
