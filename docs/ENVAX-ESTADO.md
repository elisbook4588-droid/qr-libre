# ENVAX Pay — estado de integración

Repositorio: https://github.com/elisbook4588-droid/qr-libre
Rama de desarrollo: envax-pay/development
Base del fork: 39e5ee10552c4608e343b3c754fe35d2175a0378
Commit de voz: e66f81d515430c10dd66643eca2ebc7a87ba4510

## Integrado
- RepeatPlan, VoiceWorker, VoicePreferences.
- SpeakerService y LocalAnnouncer: cola local, intervalos después de la voz, prioridad a avisos nuevos, acción de silenciar repeticiones.
- SettingsScreen: 1/2/3/5 anuncios, intervalos 3/5/10/15/30 s.
- Listener: entrega local antes de Bluetooth.
- Pruebas JUnit del planificador añadidas. El paquete original contiene una prueba JVM independiente; no confundir con validación Android.

## No verificado en esta integración
- Compilación Android, ejecución de JUnit, latencia física, Bluetooth bajo ráfagas, TTS offline, recepción con pantalla apagada.
- No hay APK ENVAX Pay firmada ni release.
- El upstream reconoce un patrón Nequi Bre-B. Bancolombia y Daviplata no se habilitan sin muestras reales y verificación del origen.
- Email remoto, endpoints upstream, firma y renombrado requieren auditoría antes de distribuir.
- Los módulos financieros y de sincronización descritos en ENVAX-ARQUITECTURA.md están pendientes; no son funcionalidades existentes.
- No usar apply.py del paquete sobre esta rama: los cambios ya se integraron.
- Se retiran workflows heredados de esta rama; revisar Settings > Actions del repositorio, pues no se ha verificado su estado global ni se ha cambiado main.
