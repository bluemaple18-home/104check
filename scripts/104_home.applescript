-- 出勤入口唯一網址政策；不操作瀏覽器或修改網址。
on isHomeURL(candidateURL)
    considering case
        if candidateURL is "https://pro.104.com.tw/psc2" or candidateURL is "https://pro.104.com.tw/psc2/" then return true
        set queryText to missing value
        repeat with prefixText in {"https://pro.104.com.tw/psc2?", "https://pro.104.com.tw/psc2/?"}
            set prefixText to contents of prefixText
            if candidateURL starts with prefixText and (length of candidateURL) > (length of prefixText) then
                set queryText to text ((length of prefixText) + 1) thru -1 of candidateURL
                exit repeat
            end if
        end repeat
        if queryText is missing value then return false
        set previousDelimiters to AppleScript's text item delimiters
        set AppleScript's text item delimiters to "&"
        set queryItems to text items of queryText
        set AppleScript's text item delimiters to previousDelimiters
        repeat with queryItem in queryItems
            if contents of queryItem is not "m=b" then return false
        end repeat
        return true
    end considering
end isHomeURL
