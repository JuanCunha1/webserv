#pragma once

#include <vector>

#include "network/Socket.hpp"
#include "network/Client.hpp"
#include "CGI/CgiManager.hpp"

#include <iostream>
#include <stdexcept>
#include <vector>
#include <poll.h>
#include <cerrno>
#include <algorithm>
#include <cctype>
#include <map>
#include <string>
#include <csignal>
#include <sys/stat.h>
#include <unistd.h>

#include "config/ConfigParser.hpp"

#include "protocol/ResponseBuilder.hpp"
#include "protocol/handlers/GetHandler.hpp"
#include "protocol/handlers/PostHandler.hpp"
#include "protocol/handlers/DeleteHandler.hpp"
#include "../../include/protocol/handlers/HandlerUtils.hpp"
#include "CGI/CgiEnvironment.hpp"


static const int CLIENT_TIMEOUT = 5;
static const int CGI_TIMEOUT = 10;
static const size_t CGI_MAX_OUTPUT = 128 * 1024 * 1024;

class Server
{
	private:
		std::vector<Socket *>		_sockets;
		std::vector<Client *>		_clients;
		std::vector<struct pollfd>	_pollFds;
		std::vector<ServerConfig>	_serverConfigs;
		CgiManager					_cgiManager;

		Server();
		Server(const Server &other);
		Server &operator=(const Server &other);

		void addClient(size_t socketIndex);
		void removeClient(size_t index);

		bool handlePollEvent(size_t index);
		void handleServerEvent(size_t index);
		void handleClientEvent(size_t index);
		void handleClientRead(size_t index);
		void handleClientWrite(size_t index);
		void processClientRequest(size_t index);
		void handleServerError(size_t index);
		void handleCgiEvent(size_t index);
		bool startCgi(int clientFd, const std::string &interpreter,
			const std::string &scriptPath,
			const std::vector<std::string> &environment,
			const std::string &requestBody);
		void finishCgi(CgiTask *task, int errorStatus);
		void removeCgiPollFds(CgiHandler *handler);
		void removePollFdByFd(int fd);
		void checkCgiTasks(std::time_t now);

		int findPollFd(int fd) const;

		void addListeningSocket(Socket *socket);
		bool isListeningSocket(int fd) const;
		bool hasListeningSocket(const std::string &host, int port) const;

		bool isCgiFd(int fd) const;
		Socket *findListeningSocket(int fd);
		Client *findClient(int fd);

		ServerConfig *findServerConfig(int port);
		LocationConfig *findLocation(
			ServerConfig &server,
			const std::string &uri
		);

	public:
		Server(std::vector<ServerConfig> serverConfigs);
		~Server();

		void checkTimeouts();
		void setupSignals();
		void start();
		void run();
};
