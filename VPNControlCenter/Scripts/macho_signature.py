"""Verify embedded ad-hoc CodeDirectory page hashes; this does not establish Apple trust."""
import hashlib, math, struct

def verify_embedded_signature(image, offset, size):
    assert offset >= 0 and size >= 12 and offset + size <= len(image)
    signature = image[offset:offset+size]
    magic, length, count = struct.unpack_from('>III', signature)
    assert magic == 0xfade0cc0 and 12 + 8 * count <= length <= size
    directories = []
    for index in range(count):
        slot, position = struct.unpack_from('>II', signature, 12 + 8*index)
        assert position + 8 <= length
        blobmagic, blobsize = struct.unpack_from('>II', signature, position)
        assert blobsize >= 8 and position + blobsize <= length
        if blobmagic != 0xfade0c02: continue
        directory = signature[position:position+blobsize]
        assert len(directory) >= 44
        _, _, version, flags, hash_offset, ident_offset, special, slots, code_limit = struct.unpack_from('>9I', directory)
        hash_size, hash_type, platform, page_power = struct.unpack_from('>4B', directory, 36)
        assert page_power <= 30
        if version >= 0x20300 and code_limit == 0:
            assert len(directory) >= 64
            code_limit = struct.unpack_from('>Q', directory, 56)[0]
        assert 0 < code_limit <= offset
        page_size = (1 << page_power) if page_power else code_limit
        assert slots == math.ceil(code_limit / page_size)
        assert 0 <= hash_offset - special * hash_size and hash_offset + slots * hash_size <= len(directory)
        assert 0 <= ident_offset < len(directory)
        algorithms = {1:'sha1', 2:'sha256', 3:'sha256', 4:'sha384'}
        assert hash_type in algorithms
        algorithm = algorithms[hash_type]
        expected_size = 20 if hash_type == 3 else hashlib.new(algorithm).digest_size
        assert hash_size == expected_size
        for page in range(slots):
            chunk = image[page*page_size:min((page+1)*page_size,code_limit)]
            digest = hashlib.new(algorithm, chunk).digest()[:hash_size]
            stored = directory[hash_offset+page*hash_size:hash_offset+(page+1)*hash_size]
            assert digest == stored, 'CodeDirectory page hash mismatch'
        directories.append({'slot':slot,'algorithm':algorithm,'hash_size':hash_size,'pages':slots,'ad_hoc_flag':bool(flags & 2)})
    assert directories, 'No CodeDirectory found'
    # ldid may leave CS_ADHOC unset even for its local signature; hash integrity is the guarantee here.
    return directories
