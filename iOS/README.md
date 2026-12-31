# Agent Suite para iPhone · 0.1.0 (candidato)

Consulta desde el iPhone el progreso de los agentes registrados en tu Mac y envía instrucciones a su coordinador real. No incluye cuentas de Agent Suite ni servidores en la nube.

## Empezar
1. Conecta el Mac y el iPhone mediante Tailscale, con permisos y controles de acceso apropiados.
2. En Agent Suite para macOS, habilita la pasarela privada HTTPS con Tailscale Serve; genera un QR de vinculación.
3. En el iPhone abre Agent Suite. Escanea el QR, confirma que la dirección HTTPS corresponde al Mac y pulsa Vincular. También puedes introducir la dirección y el código de ocho dígitos manualmente.
4. Abre un proyecto y entra en **Chat del coordinador**. Los agentes y perfiles históricos tienen sus propios chats.

La vinculación concede acceso a todos los proyectos registrados y sus chats en la pasarela del Mac; vincula únicamente dispositivos de confianza. La aplicación necesita una conexión activa con el Mac. Un perfil histórico no es una sesión real y las preguntas pueden permanecer pendientes; no se inicia ni se despierta ninguna IA desde este cliente.
El código no se guarda. El dispositivo almacena el token, su identificador y la dirección HTTPS autorizada juntos en un único registro del llavero, accesible solo cuando está desbloqueado. El token no se puede cargar separado de su origen autorizado. Las solicitudes se envían únicamente mediante HTTPS con certificado confiable por iOS; no se siguen redirecciones. No se conserva una copia local del historial de chat. Revoca el dispositivo desde el Mac y elimina el vínculo local para retirar el acceso.

## Compilar
Requiere Xcode 27.3 (candidato probado con este entorno), destino mínimo iOS 17. Abre AgentSuiteMobile.xcodeproj, elige tu equipo de firma y ejecuta en un dispositivo autorizado. El proyecto no incluye equipo, certificados, perfiles de aprovisionamiento ni identificadores personales.
Las compilaciones genéricas no están firmadas ni son instalables directamente. El archivo `AgentSuiteMobile-0.1.0-unsigned-requires-signing.ipa` contiene la app arm64 de iPhone, sin certificados, perfiles ni firma. Si utilizas un gestor de instalación autorizado que firma apps para tu propio dispositivo, como SideStore, selecciona el IPA para firmarlo con tu propia cuenta y aprovisionamiento válidos. La compatibilidad con SideStore no ha sido probada. La alternativa verificable de desarrollo es abrir el proyecto en Xcode, seleccionar tu propio equipo de firma y compilar para tu dispositivo. Para distribución general se necesita firma y aprovisionamiento Apple válidos o App Store/TestFlight con aprobación correspondiente.

## Ayuda
El botón de ayuda reabre un recorrido de vinculación y explica los cuatro estados del chat. Si no se concede cámara, utiliza el ingreso manual. Si el Mac está desconectado, reconecta Tailscale y vuelve a actualizar.

## Estado de publicación
Candidato local; pruebas visuales, cámara, vinculación física con una pasarela real y firma de distribución pendientes. No se ha publicado. Licencia y repositorio público deberán aprobarse antes de distribución. Icono original compartido con Agent Suite para macOS.
