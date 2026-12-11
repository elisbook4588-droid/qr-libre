# ENVAX Pay — bloqueantes

| Bloqueante | Clase | Impacto | Resolución |
|---|---|---|---|
| Token/proyecto Supabase ausente | A/B | No permite migrar ni probar PostgREST remoto | El propietario ejecuta `supabase login` y selecciona proyecto propio |
| Docker daemon no disponible | C | Impide runner Supabase local estándar | Iniciar Docker o usar PostgreSQL aislado |
| AVD no aparece en ADB | C | Impide pruebas Android automatizadas en emulador | Corregir locks/permisos del AVD o instalar un AVD limpio |
| Keystore privado ausente | B | Impide APK release | Configurar `QR_LIBRE_KEYSTORE_PROPERTIES` con keystore no-debug respaldado |
| Teléfono y notificaciones reales | D | Impide certificación del listener/parsers | Conectar dispositivo autorizado y ejecutar muestras reales |
| URL HTTPS pública | E | Impide operación remota | Elegir hosting gratuito y configurar variables Supabase |
| Transferencia real autorizada | D/E | Impide validar coincidencia bancaria real | El propietario ejecuta una transferencia pequeña autorizada |

No se necesita API bancaria paga, Wappsi, Meta, DVR ni Actions.

