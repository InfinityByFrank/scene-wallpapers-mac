#!/bin/zsh
# Compila los dos programas. Necesita las herramientas de Apple: xcode-select --install
cd "${0:A:h}" || exit 1
swiftc -O -suppress-warnings -Xcc -DGL_SILENCE_DEPRECATION escena.swift -o escena.nuevo && mv escena.nuevo escena &&
swiftc -O -suppress-warnings fondo.swift -o fondo.nuevo && mv fondo.nuevo fondo && echo "Listo. Abre fondos.command para elegir un fondo."
