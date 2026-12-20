#!/bin/sh
# Đóng gói app vòng và chép vào app iPhone.
set -e
cd "$(dirname "$0")/../band"
npm test && rm -rf dist && npx aiot build
cp dist/*.rpk ../ios/App/Resources/bandapp.rpk
node -e 'const m=require("./src/manifest.json");require("fs").writeFileSync("../ios/App/Resources/bandapp.json",JSON.stringify({package:m.package,versionCode:m.versionCode,versionName:m.versionName})+"\n")'
