#!/bin/sh
# Builds the example app with the SDK's sources, installs it on the booted iOS Simulator and opens it.
#
#   FEEDBAQ_WORKSPACE=<workspace id> FEEDBAQ_ORIGIN=http://localhost:3111 \
#   FEEDBAQ_STUDY=http://localhost:3111/<workspace>/<study> Example/run.sh
#
# AUTO_OPEN=1 opens the study a second after launch. AUTO_TRACK=1 reports "signup_done" a second after launch. Needs Xcode and a booted simulator.
set -e
cd "$(dirname "$0")"
SOURCES=../Sources/Feedbaq
OUT=build
APP="$OUT/Example.app"
TARGET=arm64-apple-ios15.0-simulator

mkdir -p "$OUT/module" "$APP"
xcrun -sdk iphonesimulator swiftc -target $TARGET -Onone -g -D DEBUG -module-name Feedbaq \
  -emit-module -emit-module-path "$OUT/module/Feedbaq.swiftmodule" -emit-library -static -o "$OUT/libFeedbaq.a" $SOURCES/*.swift
xcrun -sdk iphonesimulator swiftc -target $TARGET -Onone -g -parse-as-library -I "$OUT/module" -L "$OUT" -lFeedbaq App.swift -o "$APP/Example"
cp Info.plist "$APP/Info.plist"
codesign -s - --force "$APP" 2>/dev/null

xcrun simctl install booted "$APP"
SIMCTL_CHILD_FEEDBAQ_WORKSPACE="$FEEDBAQ_WORKSPACE" \
SIMCTL_CHILD_FEEDBAQ_ORIGIN="$FEEDBAQ_ORIGIN" \
SIMCTL_CHILD_FEEDBAQ_STUDY="$FEEDBAQ_STUDY" \
SIMCTL_CHILD_AUTO_OPEN="$AUTO_OPEN" \
SIMCTL_CHILD_AUTO_TRACK="$AUTO_TRACK" \
  xcrun simctl launch --terminate-running-process booted to.feedbaq.example.swift
