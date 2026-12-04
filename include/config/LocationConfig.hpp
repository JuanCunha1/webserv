#pragma once

#include <string>
#include <vector>
#include <map>

struct LocationConfig
{
    std::string path;
    std::vector<std::string> allowedMethods;
    bool autoindex;
    std::string uploadPath;
    std::string root;
    std::string index;
    std::map<std::string, std::string> cgiInterpreters;

    LocationConfig()
        : autoindex(false)
    {
    }
};
