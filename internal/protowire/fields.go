package protowire

import (
	"encoding/binary"
	"errors"
)

const (
	Varint  = 0
	Fixed64 = 1
	Bytes   = 2
	Fixed32 = 5
)

var errMalformed = errors.New("malformed protobuf message")

type Field struct {
	Type   uint64
	Number uint64
	Data   []byte
}

type Fields map[uint64]Field

// Decode retains only fields through lastTag. Byte fields reference the input.
func Decode(data []byte, lastTag uint64) (Fields, error) {
	fields := make(Fields)
	for len(data) > 0 {
		tag, n := binary.Uvarint(data)
		if n <= 0 || tag>>3 == 0 {
			return nil, errMalformed
		}
		data = data[n:]
		field := Field{Type: tag & 7}
		var size uint64
		switch field.Type {
		case Varint:
			v, n := binary.Uvarint(data)
			if n <= 0 {
				return nil, errMalformed
			}
			field.Number = v
			data = data[n:]
		case Fixed64:
			size = 8
		case Bytes:
			v, n := binary.Uvarint(data)
			if n <= 0 {
				return nil, errMalformed
			}
			size = v
			data = data[n:]
		case Fixed32:
			size = 4
		default:
			return nil, errMalformed
		}
		if size > uint64(len(data)) {
			return nil, errMalformed
		}
		field.Data = data[:size]
		data = data[size:]
		if tag>>3 <= lastTag {
			fields[tag>>3] = field
		}
	}
	return fields, nil
}

func (fields Fields) Message(tag, lastTag uint64) (Fields, error) {
	if field := fields[tag]; field.Type == Bytes {
		return Decode(field.Data, lastTag)
	}
	return nil, nil
}

func (fields Fields) Text(tag uint64) string {
	if field := fields[tag]; field.Type == Bytes {
		return string(field.Data)
	}
	return ""
}
