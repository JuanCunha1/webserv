#include "CGI/CgiManager.hpp"

#include <stdexcept>

CgiTask::CgiTask(int clientFd, CgiHandler *handler)
	: _clientFd(clientFd), _handler(handler)
{
	if (clientFd < 0 || handler == NULL)
		throw std::invalid_argument("Invalid CGI task");
}

int CgiTask::getClientFd() const
{
	return _clientFd;
}

CgiHandler *CgiTask::getHandler() const
{
	return _handler;
}

bool CgiTask::usesFd(int fd) const
{
	if (fd < 0 || _handler == NULL)
		return false;
	return _handler->getStdinFd() == fd || _handler->getStdoutFd() == fd;
}

CgiManager::CgiManager() : _tasks()
{
}

CgiManager::~CgiManager()
{
	for (size_t i = 0; i < _tasks.size(); ++i)
	{
		delete _tasks[i]->getHandler();
		delete _tasks[i];
	}
	_tasks.clear();
}

bool CgiManager::add(int clientFd, CgiHandler *handler)
{
	if (clientFd < 0 || handler == NULL || findCgiByClient(clientFd) != NULL)
		return false;

	CgiTask *task = new CgiTask(clientFd, handler);
	try
	{
		_tasks.push_back(task);
	}
	catch (...)
	{
		delete task;
		throw;
	}
	return true;
}

CgiTask *CgiManager::findCgiByClient(int clientFd) const
{
	for (size_t i = 0; i < _tasks.size(); ++i)
		if (_tasks[i]->getClientFd() == clientFd)
			return _tasks[i];
	return NULL;
}

CgiTask *CgiManager::findCgiByFd(int pipeFd) const
{
	for (size_t i = 0; i < _tasks.size(); ++i)
		if (_tasks[i]->usesFd(pipeFd))
			return _tasks[i];
	return NULL;
}

bool CgiManager::remove(CgiTask *task)
{
	if (task == NULL)
		return false;
	for (std::vector<CgiTask *>::iterator it = _tasks.begin();
		 it != _tasks.end(); ++it)
	{
		if (*it == task)
		{
			delete (*it)->getHandler();
			delete *it;
			_tasks.erase(it);
			return true;
		}
	}
	return false;
}

bool CgiManager::removeCgiByClient(int clientFd)
{
	return remove(findCgiByClient(clientFd));
}

size_t CgiManager::size() const
{
	return _tasks.size();
}

CgiTask *CgiManager::at(size_t index) const
{
	return index < _tasks.size() ? _tasks[index] : NULL;
}
