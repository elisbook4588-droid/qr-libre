# ENVAX Pay — preparación de release

## Estado: NO LISTA PARA PRODUCCIÓN

### PASS

- Rama piloto actualizada.
- Pruebas Android full/lite históricas: 386 por variante.
- Contratos P0 y migraciones 001–020 compilados en PostgreSQL aislado.
- La compilación release rechaza debug keystore.
- No se usan servicios de pago, APIs bancarias comerciales ni Actions.

### BLOCKED

1. Configurar Supabase remoto propio por HTTPS.
2. Ejecutar migraciones remotas sin reset destructivo.
3. Configurar `web/.env.local` solo con URL y anon key, nunca `service_role`.
4. Configurar keystore privado y generar `assembleFullRelease`.
5. Probar APK en teléfono físico y conceder Notification Listener.
6. Verificar Nequi/Bre-B con transferencia autorizada.
7. Publicar frontend en URL HTTPS gratuita y comprobar ambos dispositivos.

No se marca release lista hasta que cada punto tenga salida capturada, fecha, entorno y responsable.

