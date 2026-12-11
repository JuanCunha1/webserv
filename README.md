*This project has been created as part of the 42 curriculum by jmarques, gpolo.*

# Description

A`webserv` is an HTTP server written in **C++** as part of the 42 curriculum.

The goal of the project is to build a working web server and understand how HTTP communication works at a low level. It covers socket programming, non-blocking I/O, request parsing, response generation, routing, configuration files, and the execution of CGI programs.

The server reads its settings from a configuration file, opens the configured listening sockets, accepts client connections, processes HTTP requests, and sends the corresponding responses.

The project is designed around a single event loop using `poll()` to monitor sockets and other I/O descriptors. This allows the server to handle multiple connections without blocking while waiting for data.

## Features

The implementation include the following functionalities:

- HTTP request parsing, including headers and request bodies.
- HTTP response generation and status codes.
- Configurable listening addresses and ports.
- Multiple server configurations and route/location rules.
- Static file serving.
- Support for `GET`, `POST`, and `DELETE`.
- Request body size limits.
- File uploads and multipart form-data handling.
- CGI execution through configured interpreters.
- Non-blocking socket and pipe handling through `poll()`.
- Error responses and custom error pages.


# Instructions

## Requirements

- A C++ compiler supporting the C++ standard used by the project.
- `make`.
- A Unix-like environment (Linux or macOS).
- `curl` for command-line testing.
- An installed CGI interpreter if you want to run CGI scripts (for example, Python or PHP).


Install any CGI interpreter required by your configuration separately.

## Compilation

Clone the repository and enter the project directory:

```bash
git clone <repository-url>
cd webserv
```

Compile the project:

```bash
make
```

If the Makefile provides a full rebuild target, you can use:

```bash
make re
```

The executable is expected to be generated in the project directory. Check the Makefile if your executable has a different name or output path.

## Execution

Run the server with a configuration file:

```bash
./webserv config.conf
```

If the server starts successfully, it should display the listening address and port(s).

For example, if the configuration listens on `127.0.0.1:8080`, open the following address in a browser:

```text
http://127.0.0.1:8080/
```

Stop the server with `Ctrl+C`.

## Configuration

The configuration file defines listening settings and the behavior of routes/locations.

The following is an illustrative example.

``` nginx
server {
    listen 127.0.0.1:8080;
    server_name localhost;

    root ./www;
    index index.html;

    client_max_body_size 10M;

    location / {
        allowed_methods GET POST DELETE;
        autoindex off;
        client_max_body_size 100;
    }

    location /uploads {
        root ./www;
        allowed_methods GET POST DELETE;
        upload_enable on;
        upload_store ./uploads;
    }

    error_page 404 ./www/errors/404.html;
}
```

### Common configuration concepts

  Setting                  Purpose
  ------------------------ ------------------------------------------------
  `listen`                 Address and port used by the server
  `server_name`            Name used when selecting a virtual server
  `root`                   Base directory used to resolve requested files
  `index`                  Default file for directory requests
  `client_max_body_size`   Maximum accepted request body size
  `location`               Route-specific behavior
  `allowed_methods`        Methods accepted by a route
  `autoindex`              Whether directory listings are enabled
  `error_page`             Custom error page mapping
  `cgi`                    Maps a file extension to an interpreter


## Basic tests

You can test the server with a browser or `curl`.

### GET

``` bash
curl -i http://127.0.0.1:8080/
```

### Request a specific file

``` bash
curl -i http://127.0.0.1:8080/index.html
```

### POST

``` bash
curl -i -X POST \
  -H "Content-Type: application/x-www-form-urlencoded" \
  --data "name=test&message=hello" \
  http://127.0.0.1:8080/
```

### DELETE

``` bash
curl -i -X DELETE http://127.0.0.1:8080/uploads/example.txt
```

The result depends on the route configuration, file permissions, and
whether the requested resource exists.

### Check error handling

``` bash
curl -i http://127.0.0.1:8080/does-not-exist
```

### Check partial or larger request bodies

``` bash
curl -i -X POST \
  -H "Content-Type: text/plain" \
  --data-binary @large-test-file.txt \
  http://127.0.0.1:8080/
```

### Test with a browser

Visit the configured address, for example:

``` text
http://127.0.0.1:8080/
```

The response depends on the configured routes, file permissions, and whether the requested resource exists.

For more complete testing, check malformed requests, unsupported methods, incomplete requests, large bodies, upload permissions, CGI failures, multiple simultaneous clients, partial socket reads/writes, and client disconnects.


## Project structure

The source code is organized by responsibility. The exact filenames may
differ, but the main areas are:

  -----------------------------------------------------------------------
  Module                              Responsibility
  ----------------------------------- -----------------------------------
  Configuration                       Reads and validates the server
                                      configuration

  Network                             Listening sockets, client
                                      connections, and the `poll()` event
                                      loop

  HTTP                                Request parsing and HTTP message
                                      representation

  Response                            Resource resolution and HTTP
                                      response construction

  CGI                                 Starts CGI processes and manages
                                      their input/output pipes

  Utilities                           Shared helpers and common
                                      functionality
  -----------------------------------------------------------------------

# HTTP Protocols and Handlers

## Description

This contribution to the Webserv project implements HTTP request and response handling in C++98. It covers parsing HTTP messages, representing requests and responses, and handling the `GET`, `POST`, and `DELETE` methods.

The protocol components are:

- **`Request`** stores the HTTP method, target, version, headers, and body. Header lookups are case-insensitive.
- **`RequestParser`** parses incoming request data incrementally, since data may arrive in multiple socket reads. It supports `Content-Length`, chunked transfer encoding, a configurable body-size limit, and incomplete, complete, and error states.
- **`Response`** represents an HTTP response and serializes its version, status, reason phrase, headers, and body.
- **`ResponseBuilder`** provides helper functions to create successful and error responses with headers such as `Content-Length`, `Content-Type`, and `Connection`.

The handlers operate on parsed `Request` objects and return `Response` objects:

- **`GetHandler`** serves files from the configured document root, handles index files and optional directory listings, and reports resource errors.
- **`PostHandler`** writes the request body to the configured upload directory. In this implementation, the target URL provides the uploaded file name.
- **`DeleteHandler`** removes a file from the configured upload directory and returns the appropriate HTTP response.

## CGI

CGI allows the server to execute an external program to generate a
response.

To use CGI:

1.  Configure the relevant file extension and interpreter using syntax
    supported by this project.
2.  Make sure the interpreter is installed.
3.  Make sure the CGI script exists and has the required permissions.
4.  Send a request to the script's URI.

Example interpreters include Python and PHP. The actual interpreter path
and CGI configuration depend on your environment.

When debugging CGI, check:

-   The resolved script path.
-   The interpreter path and execute/read permissions.
-   The environment variables passed to the process.
-   The request body written to the CGI standard input.
-   The CGI process exit status.
-   Data read from CGI standard output and standard error.
-   Correct handling of pipe readiness and child-process termination.

# Resources

## Documentation and references

The following references are useful for understanding the protocols and system calls used in this project:

- **HTTP specifications — RFC 9110 (HTTP Semantics):** https://www.rfc-editor.org/rfc/rfc9110
- **HTTP/1.1 — RFC 9112 (Message Syntax and Routing):** https://www.rfc-editor.org/rfc/rfc9112
- **Beej's Guide to Network Programming:** https://beej.us/guide/bgnet/
- **Linux `poll()` manual:** https://man7.org/linux/man-pages/man2/poll.2.html
- **Linux `socket()` manual:** https://man7.org/linux/man-pages/man2/socket.2.html
- **Linux `recv()` manual:** https://man7.org/linux/man-pages/man2/recv.2.html
- **Linux `send()` manual:** https://man7.org/linux/man-pages/man2/send.2.html
- **Linux `fork()` manual:** https://man7.org/linux/man-pages/man2/fork.2.html
- **Linux `execve()` manual:** https://man7.org/linux/man-pages/man2/execve.2.html
- **Common Gateway Interface (CGI) — RFC 3875:** https://www.rfc-editor.org/rfc/rfc3875
- **MDN — An overview of HTTP:** https://developer.mozilla.org/en-US/docs/Web/HTTP/Overview
- **C++ reference:** https://en.cppreference.com/

## Use of AI
AI was used as a learning and debugging aid for the protocol and handler components. It helped answer questions about HTTP requests and responses, explain parsing and handler code, identify implementation issues, and suggest tests for checking expected behavior. The explanations and suggestions were reviewed and adapted by the project authors.
