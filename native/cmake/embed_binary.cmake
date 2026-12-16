file(READ "${INPUT}" content HEX)
string(REGEX REPLACE "([0-9a-f][0-9a-f])" "0x\\1," content "${content}")
file(WRITE "${OUTPUT}.tmp" "#include <cstddef>\nextern \"C\" const unsigned char ${SYMBOL}[] = {${content}};\nextern \"C\" const std::size_t ${SYMBOL}_size = sizeof(${SYMBOL});\n")
file(RENAME "${OUTPUT}.tmp" "${OUTPUT}")
