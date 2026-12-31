# Candidato 0.2.1 · evaluación previa a publicación

- PASS: proyecto Xcode reutilizable, sin equipo de firma ni aprovisionamiento.
- PASS: compilación Release genérica para iOS y iOS Simulator (Xcode 27.3), sin firma.
- PASS: fixture de transporte sin servidor ni credenciales reales; valida QR, origen HTTPS, redirecciones rechazadas, conexión, snapshot, mensajes por proyecto y globales, estados del coordinador, compatibilidad de pasarela y logout.
- PASS: destino de dispositivo iOS 17.0, identificador genérico, icono original reutilizado; manifest de privacidad; sin excepciones ATS.
- PASS (inspección de fuente): confirmación explícita de URL, código temporal no persistido, token/id/URL vinculados en un registro atómico del llavero WhenUnlockedThisDeviceOnly, sin caché HTTP, estados de mensajes reales y tutorial reabrible.
- PENDIENTE: compilación firmada con equipo elegido por el propietario; prueba en iPhone, QR y cámara físicos, Tailscale y pasarela reales, revocación extremo a extremo, VoiceOver y tamaño de texto, revisión visual.
- PENDIENTE: autorización de repositorio público, licencia, capturas públicas sintéticas y revisión independiente antes de publicar.
- No se ha instalado, abierto, publicado ni generado un IPA instalable. El IPA sin firmar queda disponible como paquete de desarrollo para firma autorizada por el propietario; su instalación no está probada.
