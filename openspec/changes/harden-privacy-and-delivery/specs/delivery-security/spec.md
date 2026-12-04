## ADDED Requirements

### Requirement: High-entropy access token
The system MUST generate the download URL token with at least 16 characters from a 31-character unambiguous alphabet (about 80 bits) using the system random number generator, and MUST generate a new token each time the server starts.

#### Scenario: Token length
- **WHEN** a token is generated
- **THEN** it has 16 characters and every character belongs to the alphabet

#### Scenario: Token changes between starts
- **WHEN** the user stops sharing and starts it again
- **THEN** the new URL contains a different token and the old URL returns 403

### Requirement: Wrong-token throttling
The system MUST throttle remote addresses that repeatedly request paths without the valid token. After 10 forbidden responses to the same address within 60 seconds, the server MUST answer that address with 429 and a `Retry-After` header for 60 seconds, without resolving routes. The throttle table MUST be bounded in size.

#### Scenario: Guessing is throttled
- **WHEN** one address sends 10 requests with a wrong token within 60 seconds
- **THEN** its next request, even with the correct token, receives 429 with `Retry-After: 60`

#### Scenario: Other addresses unaffected
- **WHEN** one address is throttled
- **THEN** requests from other addresses with the correct token still succeed

#### Scenario: Throttle expires
- **WHEN** 60 seconds pass after an address was throttled
- **THEN** its requests with the correct token succeed again

### Requirement: Connection limits and timeouts
The system MUST limit open connections to 16 and cancel excess connections. It MUST cancel a connection that has not delivered a complete request head within 10 seconds, and MUST cancel a connection whose outgoing chunk is not accepted within 30 seconds.

#### Scenario: Connection flood
- **WHEN** 17 clients hold connections open without sending a request
- **THEN** the 17th connection is closed and the server still answers a valid request after the idle ones time out

#### Scenario: Silent client
- **WHEN** a client connects and sends nothing
- **THEN** the server closes the connection after 10 seconds

### Requirement: Local-network peers only
The system MUST accept connections only from loopback, link-local, and private-range peer addresses (IPv4 10/8, 172.16/12, 192.168/16, 169.254/16, 127/8; IPv6 ::1, fe80::/10, fc00::/7, with IPv4-mapped addresses evaluated as IPv4), and MUST NOT accept connections over a cellular interface.

#### Scenario: Private peer accepted
- **WHEN** a PC at 192.168.1.50 requests the correct URL
- **THEN** the request is served

#### Scenario: Public peer refused
- **WHEN** a connection arrives from a public address such as 203.0.113.7
- **THEN** it is closed without reading a request

#### Scenario: Hotspot range accepted
- **WHEN** the phone shares Personal Hotspot and a PC at 172.20.10.2 requests the correct URL
- **THEN** the request is served

### Requirement: Hardened HTTP responses
The system MUST send `Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and `Referrer-Policy: no-referrer` on every response, MUST send a restrictive `Content-Security-Policy` on the HTML index, and MUST restrict the filename in `Content-Disposition` to the characters letters, digits, `.`, `_` and `-`, replacing all others with `_`.

#### Scenario: Headers present
- **WHEN** any response is returned, including 403, 404 and 206
- **THEN** the three headers are present

#### Scenario: Unsafe file name
- **WHEN** a part name contains a quote, CR/LF or non-ASCII character
- **THEN** the `Content-Disposition` filename contains only allowed characters and the response has no injected header

### Requirement: Unencrypted transfer warning
The system MUST tell the user, before they start the Wi-Fi transfer and while it is running, that the download page is not encrypted and should only be used on a trusted network. On a Personal Hotspot network the message MAY be shortened.

#### Scenario: Warning before start
- **WHEN** the user opens Send to PC and the server is not running
- **THEN** the screen shows the unencrypted-transfer warning next to the Start button

#### Scenario: Warning while serving
- **WHEN** the server is running on a Wi-Fi network
- **THEN** the warning is visible with the address and QR code
