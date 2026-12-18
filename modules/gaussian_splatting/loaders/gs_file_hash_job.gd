class_name GSFileHashJob
extends RefCounted
## Pure bounded CPU IO shared by source verification and checkpoint verification.
class Digest:
	var _native:Object
	var _portable:HashingContext
	var _ok:=true
	func _init()->void:
		if ClassDB.class_exists("GSWindowsDigest"):
			_native=ClassDB.instantiate("GSWindowsDigest")
			if _native and _native.is_ready():return
			_native=null
		_portable=HashingContext.new()
		_ok=_portable.start(HashingContext.HASH_SHA256)==OK
	func update(data:PackedByteArray)->void:
		if not _ok or data.is_empty():return
		_ok=_native.append_bytes(data) if _native else _portable.update(data)==OK
	func finish()->PackedByteArray:
		if not _ok:return PackedByteArray()
		return _native.finish_bytes() if _native else _portable.finish()

## Decode and verify the same byte stream, overlapping SHA with conversion.
## Two slots bound retained input regardless of total file size.
class Stream:
	var _thread:=Thread.new()
	var _guard:=Mutex.new()
	var _available:=Semaphore.new()
	var _space:=Semaphore.new()
	var _queue:Array[PackedByteArray]=[]
	var _small:=PackedByteArray()
	var _digest:Digest
	var elapsed_us:=0
	var bytes:=0
	func _init()->void:
		_space.post(2)
		if _thread.start(_consume)!=OK:_digest=Digest.new()
	func _consume()->PackedByteArray:
		_digest=Digest.new()
		while true:
			_available.wait()
			_guard.lock()
			var data:PackedByteArray=_queue.pop_front()
			_guard.unlock()
			if data.is_empty():break
			_apply(data)
			_space.post()
		return _digest.finish()
	func _apply(data:PackedByteArray)->void:
		var started:=Time.get_ticks_usec()
		_digest.update(data)
		elapsed_us+=Time.get_ticks_usec()-started
	func _send(data:PackedByteArray)->void:
		if not _thread.is_started():
			_apply(data)
			return
		_space.wait()
		_guard.lock()
		_queue.append(data)
		_guard.unlock()
		_available.post()
	func append(data:PackedByteArray)->void:
		if data.is_empty():return
		bytes+=data.size()
		if data.size()<65536:
			_small.append_array(data)
			if _small.size()<262144:return
		if not _small.is_empty():
			_send(_small)
			_small=PackedByteArray()
		if data.size()>=65536:_send(data)
	func finish()->PackedByteArray:
		if not _small.is_empty():_send(_small)
		if not _thread.is_started():return _digest.finish()
		_send(PackedByteArray())
		return _thread.wait_to_finish()

var _mutex:=Mutex.new()
var _cancelled:=false
var _done:=false
var _thread:Thread
var _result:Dictionary={}
func cancel()->void:
	_mutex.lock();_cancelled=true;_mutex.unlock()
func is_cancelled()->bool:
	_mutex.lock();var value:=_cancelled;_mutex.unlock();return value
func is_done()->bool:
	_mutex.lock();var value:=_done;_mutex.unlock();return value
func start(path:String,ranges:Array=[])->Error:
	_thread=Thread.new()
	return _thread.start(func():
		var result:=hash_file(path,ranges,is_cancelled)
		_mutex.lock();_result=result;_done=true;_mutex.unlock()
	)
func join()->Dictionary:
	if _thread and _thread.is_started():_thread.wait_to_finish()
	_thread=null
	_mutex.lock();var result:=_result.duplicate(true);_mutex.unlock();return result
static func hash_file(path:String,ranges:Array=[],stop:Callable=Callable())->Dictionary:
	var started:=Time.get_ticks_usec();var file:=FileAccess.open(path,FileAccess.READ)
	if not file:return {"error":"Cannot read file: "+path,"code":ERR_FILE_CANT_READ}
	var size:=file.get_length();var modified:=FileAccess.get_modified_time(path)
	var sections:Array=ranges if not ranges.is_empty() else [{"file_offset":0,"bytes":size}]
	var digests:Array[PackedByteArray]=[]
	for section in sections:
		var offset:=int(section.file_offset);var amount:=int(section.get("bytes",int(section.get("count",0))*240))
		if offset<0 or amount<0 or offset+amount>size:file.close();return {"error":"Invalid verification range","code":ERR_FILE_CORRUPT}
		file.seek(offset);var remaining:=amount;var hash:=Digest.new()
		while remaining>0:
			if stop.is_valid() and stop.call():file.close();return {"error":"Verification cancelled","code":ERR_SKIP}
			var data:=file.get_buffer(mini(4*1048576,remaining))
			if data.is_empty():file.close();return {"error":"File became unreadable","code":ERR_FILE_CANT_READ}
			hash.update(data);remaining-=data.size()
		var digest:=hash.finish()
		if digest.size()!=32:return {"error":"Cannot verify source digest","code":ERR_FILE_CORRUPT}
		digests.append(digest)
	var changed:=file.get_length()!=size or FileAccess.get_modified_time(path)!=modified
	file.close()
	if changed:return {"error":"File changed during verification","code":ERR_FILE_CORRUPT}
	return {"bytes":size,"sha256":digests[0].hex_encode(),"digests":digests,"elapsed_us":Time.get_ticks_usec()-started}
